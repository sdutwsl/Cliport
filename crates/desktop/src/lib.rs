//! Native clipboard adapter: Win32, NSPasteboard, X11 and Wayland data-control.
//! One owner thread keeps X11 selections alive. Only changes after startup are shared.
mod monitor;

use anyhow::{Context, Result, ensure};
use arboard::{Clipboard, ImageData};
use cliport_core::{Content, Engine};
use cliport_protocol::{Clip, HTML, Item, MAX_IMAGE, PNG, TEXT};
use image::{ImageEncoder, ImageReader, codecs::png::PngEncoder};
use std::{borrow::Cow, io::Cursor, sync::Arc};
use tokio::sync::Notify;

pub trait ClipboardAdapter {
    fn snapshot(&mut self) -> Result<Option<Content>>;
    fn apply(&mut self, content: &Content) -> Result<()>;
}

pub struct Native {
    board: Clipboard,
    share_files: bool,
    text_only: bool,
}

impl Native {
    pub fn open(share_files: bool, text_only: bool) -> Result<Self> {
        Ok(Self {
            board: Clipboard::new().context("cannot access desktop clipboard, try --headless")?,
            share_files,
            text_only,
        })
    }
}

// A temporarily locked clipboard is not an empty clipboard. Treating it as
// empty can turn old content into a "new" copy on the next successful poll.
fn available<T>(value: Result<T, arboard::Error>) -> Result<Option<T>> {
    match value {
        Ok(data) => Ok(Some(data)),
        Err(
            arboard::Error::ContentNotAvailable
            | arboard::Error::ClipboardNotSupported
            | arboard::Error::ConversionFailure,
        ) => Ok(None),
        // X11 selection owners (including xclip) can answer an unsupported
        // target with a different type. Probe the remaining formats as well.
        #[cfg(target_os = "linux")]
        Err(arboard::Error::Unknown { .. }) => Ok(None),
        Err(error) => Err(error.into()),
    }
}

impl ClipboardAdapter for Native {
    fn snapshot(&mut self) -> Result<Option<Content>> {
        if monitor::excluded()? {
            return Ok(None);
        }
        let board = &mut self.board;
        if let Some(paths) = available(board.get().file_list())?
            && !paths.is_empty()
        {
            return Ok(if self.share_files && paths.len() == 1 {
                paths.into_iter().next().map(Content::File)
            } else {
                None
            });
        }
        let text = available(board.get_text())?.filter(|s| !s.is_empty());
        if !self.text_only
            // The Windows backend reports missing CF_HTML as a generic read
            // failure. Don't discard a valid Unicode text or image selection.
            && monitor::html_available()
            && let Some(html) = available(board.get().html())?
            && !html.is_empty()
        {
            let mut items = vec![Item::new(HTML, html)];
            if let Some(s) = text {
                items.push(Item::new(TEXT, s));
            }
            return Ok(Some(Content::Clip(Clip { items })));
        }
        if let Some(text) = text {
            return Ok(Some(Content::Clip(Clip::text(text))));
        }
        if !self.text_only
            && let Some(img) = available(board.get_image())?
        {
            ensure!(img.bytes.len() <= 64 * 1024 * 1024, "image too large");
            let mut png = Vec::new();
            PngEncoder::new(&mut png).write_image(
                &img.bytes,
                img.width.try_into()?,
                img.height.try_into()?,
                image::ExtendedColorType::Rgba8,
            )?;
            ensure!(png.len() <= MAX_IMAGE, "PNG too large");
            return Ok(Some(Content::Clip(Clip {
                items: vec![Item::new(PNG, png)],
            })));
        }
        Ok(None)
    }

    fn apply(&mut self, content: &Content) -> Result<()> {
        match content {
            Content::File(path) => self.board.set().file_list(&[path])?,
            Content::Clip(clip) => {
                clip.validate()?;
                if let Some(html) = clip.get(HTML) {
                    self.board
                        .set_html(std::str::from_utf8(html)?, clip.plain())?;
                } else if let Some(png) = clip.get(PNG) {
                    let mut reader =
                        ImageReader::with_format(Cursor::new(png), image::ImageFormat::Png);
                    let mut limits = image::Limits::default();
                    limits.max_image_height = Some(8192);
                    limits.max_image_width = Some(8192);
                    limits.max_alloc = Some(64 * 1024 * 1024);
                    reader.limits(limits);
                    let image = reader.decode()?.to_rgba8();
                    self.board.set_image(ImageData {
                        width: image.width() as usize,
                        height: image.height() as usize,
                        bytes: Cow::Owned(image.into_raw()),
                    })?;
                } else {
                    self.board.set_text(clip.plain().context("missing text")?)?;
                }
            }
        }
        Ok(())
    }
}

fn fingerprint(content: &Content) -> blake3::Hash {
    match content {
        Content::Clip(clip) => clip.fingerprint(),
        Content::File(path) => blake3::hash(path.as_os_str().as_encoded_bytes()),
    }
}

fn baseline(
    monitor: &mut monitor::Monitor,
    board: &mut impl ClipboardAdapter,
) -> Result<Option<Content>> {
    if monitor.mark_current() {
        Ok(None)
    } else {
        board.snapshot()
    }
}

/// Read and write on the same worker, including the read-back after a native
/// conversion. This handles HTML decoration and PNG re-encoding by the OS.
pub async fn run(
    engine: Engine,
    share_files: bool,
    text_only: bool,
    ready: Arc<Notify>,
) -> Result<()> {
    let mut changes = engine.subscribe();
    let runtime = tokio::runtime::Handle::current();
    tokio::task::spawn_blocking(move || -> Result<()> {
        let mut board = Native::open(share_files, text_only)?;
        let mut monitor = monitor::Monitor::open();
        let first = if engine.paused() {
            None
        } else {
            baseline(&mut monitor, &mut board).ok()
        };
        let mut resample = first.is_none();
        let mut retry = resample && !engine.paused();
        let mut previous = first.flatten().as_ref().map(fingerprint);
        ready.notify_one();
        loop {
            let changed = runtime.block_on(async {
                tokio::select! {
                    biased;
                    _ = engine.stopped() => None,
                    update = changes.changed() => update.ok().map(|_|true),
                    _ = monitor.wait(retry) => Some(false),
                }
            });
            let Some(changed) = changed else { break };
            if engine.paused() {
                resample = true;
                retry = false;
                continue;
            }
            if changed {
                // A resume notification carries None. Sample its baseline immediately,
                // even on an idle clipboard, so the next copy will be recognized.
                let update = changes.borrow_and_update().clone();
                let readback = if let Some(value) = update {
                    if let Err(e) = board.apply(&value.content) {
                        engine.warn(format!("clipboard write failed: {e}"));
                        resample = true;
                        retry = true;
                        continue;
                    }
                    board.snapshot().ok()
                } else {
                    baseline(&mut monitor, &mut board).ok()
                };
                resample = readback.is_none();
                retry = resample;
                previous = readback.flatten().as_ref().map(fingerprint);
                continue;
            }
            let Ok(item) = board.snapshot() else {
                retry = true;
                continue;
            };
            retry = false;
            if changes.has_changed().unwrap_or(true) {
                resample = true;
                continue;
            }
            let key = item.as_ref().map(fingerprint);
            let fresh = key != previous && !resample;
            previous = key;
            resample = false;
            if fresh && let Some(content) = item {
                let transfer = engine.publish(content, false);
                runtime.spawn(async move {
                    if let Err(e) = transfer.await {
                        tracing::debug!("local change skipped: {e}");
                    }
                });
            }
        }
        Ok(())
    })
    .await?
}
