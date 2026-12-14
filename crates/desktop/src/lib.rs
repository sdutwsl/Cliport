//! Native clipboard adapter: Win32, NSPasteboard, X11 and Wayland data-control.
//! One owner thread keeps X11 selections alive. Only changes after startup are shared.
use anyhow::{Context, Result, ensure};
use arboard::{Clipboard, ImageData};
use cliport_core::{Content, Engine};
use cliport_protocol::{Clip, HTML, Item, MAX_IMAGE, PNG, TEXT};
use image::{ImageEncoder, ImageReader, codecs::png::PngEncoder};
use std::{borrow::Cow, io::Cursor, time::Duration};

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

impl ClipboardAdapter for Native {
    fn snapshot(&mut self) -> Result<Option<Content>> {
        let board = &mut self.board;
        if let Ok(paths) = board.get().file_list()
            && !paths.is_empty()
        {
            return Ok(if self.share_files && paths.len() == 1 {
                paths.into_iter().next().map(Content::File)
            } else {
                None
            });
        }
        let text = board.get_text().ok().filter(|s| !s.is_empty());
        if !self.text_only
            && let Ok(html) = board.get().html()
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
            && let Ok(img) = board.get_image()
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

/// Poll and write on the same worker, including the read-back after a native
/// conversion. This handles HTML decoration and PNG re-encoding by the OS.
pub async fn run(engine: Engine, share_files: bool, text_only: bool) -> Result<()> {
    let mut changes = engine.subscribe();
    let runtime = tokio::runtime::Handle::current();
    tokio::task::spawn_blocking(move || -> Result<()> {
        let mut board = Native::open(share_files, text_only)?;
        let mut previous = board.snapshot().ok().flatten().as_ref().map(fingerprint);
        let mut paused = engine.paused();
        loop {
            let changed = runtime.block_on(async {
                tokio::select! {
                    _ = engine.stopped() => None,
                    update = changes.changed() => update.ok().map(|_|true),
                    _ = tokio::time::sleep(Duration::from_millis(400)) => Some(false),
                }
            });
            let Some(changed) = changed else { break };
            if engine.paused() {
                paused = true;
                continue;
            }
            if changed {
                let Some(value) = changes.borrow_and_update().clone() else {
                    paused = true;
                    continue;
                };
                if let Err(e) = board.apply(&value.content) {
                    engine.warn(format!("clipboard write failed: {e}"));
                    continue;
                }
                previous = board
                    .snapshot()
                    .ok()
                    .flatten()
                    .as_ref()
                    .map(fingerprint)
                    .or_else(|| Some(fingerprint(&value.content)));
                paused = false;
                continue;
            }
            let Ok(item) = board.snapshot() else { continue };
            let key = item.as_ref().map(fingerprint);
            let fresh = key != previous && !paused;
            previous = key;
            paused = false;
            if fresh && let Some(content) = item {
                let app = engine.clone();
                runtime.spawn(async move {
                    if let Err(e) = app.publish(content, false).await {
                        tracing::debug!("local change skipped: {e}");
                    }
                });
            }
        }
        Ok(())
    })
    .await?
}
