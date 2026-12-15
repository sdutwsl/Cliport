//! Watch the regular selection only. Notifications carry no clipboard payload.
//! Reading and writing stay serialized on the clipboard owner thread.
use std::time::Duration;
use tokio::time::sleep;

#[cfg(target_os = "linux")]
mod linux {
    use anyhow::Result;
    use tokio::sync::mpsc;
    use wl_clipboard_rs::{
        paste::{self, Seat},
        watch::{CancelHandle, ClipboardType, Watcher},
    };
    use x11rb::{
        connection::Connection,
        protocol::{
            Event,
            xfixes::{ConnectionExt as _, SelectionEventMask as Mask},
            xproto::ConnectionExt as _,
        },
        rust_connection::RustConnection,
    };

    pub struct Wayland {
        pub events: mpsc::Receiver<()>,
        cancel: CancelHandle,
    }

    impl Wayland {
        pub fn open() -> Result<Self> {
            let mut watcher = Watcher::new(ClipboardType::Regular, Seat::Unspecified)?;
            let cancel = watcher.cancel_handle();
            let (tx, events) = mpsc::channel(1);
            std::thread::Builder::new()
                .name("cliport-wayland".into())
                .spawn(move || {
                    while let Ok(Some(_)) = watcher.next_event() {
                        // The reader samples the newest offer. Coalesce bursts.
                        if tx.is_closed() {
                            break;
                        }
                        let _ = tx.try_send(());
                    }
                })?;
            Ok(Self { events, cancel })
        }
    }

    impl Drop for Wayland {
        fn drop(&mut self) {
            self.cancel.cancel();
        }
    }

    pub struct X11(RustConnection);

    impl X11 {
        pub fn open() -> Result<Self> {
            let (conn, screen) = RustConnection::connect(None)?;
            let root = conn.setup().roots[screen].root;
            let selection = conn.intern_atom(false, b"CLIPBOARD")?.reply()?.atom;
            conn.xfixes_query_version(5, 0)?.reply()?;
            conn.xfixes_select_selection_input(
                root,
                selection,
                Mask::SET_SELECTION_OWNER
                    | Mask::SELECTION_WINDOW_DESTROY
                    | Mask::SELECTION_CLIENT_CLOSE,
            )?
            .check()?;
            Ok(Self(conn))
        }

        pub fn changed(&self) -> Result<bool> {
            let mut changed = false;
            while let Some(event) = self.0.poll_for_event()? {
                changed |= matches!(event, Event::XfixesSelectionNotify(_));
            }
            Ok(changed)
        }
    }

    pub fn excluded() -> Result<bool> {
        if std::env::var_os("WAYLAND_DISPLAY").is_none() {
            return Ok(false);
        }
        match paste::get_mime_types(paste::ClipboardType::Regular, Seat::Unspecified) {
            Ok(types) => Ok(types.contains("x-kde-passwordManagerHint")),
            Err(paste::Error::ClipboardEmpty | paste::Error::NoMimeType) => Ok(false),
            // arboard uses X11 if no data-control protocol is available.
            Err(paste::Error::MissingProtocol { .. }) => Ok(false),
            Err(error) => Err(error.into()),
        }
    }
}

#[cfg(target_os = "linux")]
pub use linux::excluded;

#[cfg(windows)]
fn counter() -> usize {
    // SAFETY: this read-only Win32 call takes no arguments or owned handles.
    unsafe { windows_sys::Win32::System::DataExchange::GetClipboardSequenceNumber() as usize }
}

#[cfg(windows)]
fn windows_format_available(name: &std::ffi::CStr) -> anyhow::Result<bool> {
    use windows_sys::Win32::System::DataExchange::{
        IsClipboardFormatAvailable, RegisterClipboardFormatA,
    };
    // SAFETY: both format names are NUL-terminated ASCII literals. Only
    // query metadata, without opening the clipboard or reading its data.
    let format = unsafe { RegisterClipboardFormatA(name.as_ptr().cast()) };
    if format == 0 {
        return Err(std::io::Error::last_os_error().into());
    }
    // SAFETY: the identifier was registered above.
    Ok(unsafe { IsClipboardFormatAvailable(format) } != 0)
}

#[cfg(windows)]
pub fn excluded() -> anyhow::Result<bool> {
    windows_format_available(c"ExcludeClipboardContentFromMonitorProcessing")
}

#[cfg(windows)]
pub fn html_available() -> bool {
    windows_format_available(c"HTML Format").unwrap_or(false)
}

#[cfg(not(windows))]
pub fn html_available() -> bool {
    true
}

#[cfg(target_os = "macos")]
fn counter() -> usize {
    objc2::rc::autoreleasepool(|_| {
        objc2_app_kit::NSPasteboard::generalPasteboard().changeCount() as usize
    })
}

#[cfg(target_os = "macos")]
pub fn excluded() -> anyhow::Result<bool> {
    use objc2_foundation::ns_string;
    Ok(objc2::rc::autoreleasepool(|_| {
        objc2_app_kit::NSPasteboard::generalPasteboard()
            .types()
            .is_some_and(|types| {
                types.containsObject(ns_string!("org.nspasteboard.ConcealedType"))
                    || types.containsObject(ns_string!("org.nspasteboard.TransientType"))
            })
    }))
}

#[cfg(not(any(target_os = "linux", target_os = "macos", windows)))]
pub fn excluded() -> anyhow::Result<bool> {
    Ok(false)
}

pub enum Monitor {
    #[cfg(target_os = "linux")]
    Wayland(linux::Wayland),
    #[cfg(target_os = "linux")]
    X11(Box<linux::X11>),
    #[cfg(any(target_os = "macos", windows))]
    Counter(usize),
    #[cfg(not(any(target_os = "macos", windows)))]
    Timer,
}

impl Monitor {
    pub fn open() -> Self {
        #[cfg(target_os = "linux")]
        {
            if std::env::var_os("WAYLAND_DISPLAY").is_some()
                && let Ok(source) = linux::Wayland::open()
            {
                tracing::debug!("using Wayland data-control notifications");
                return Self::Wayland(source);
            }
            if let Ok(source) = linux::X11::open() {
                tracing::debug!("using XFixes selection notifications");
                return Self::X11(Box::new(source));
            }
        }
        #[cfg(any(target_os = "macos", windows))]
        return Self::Counter(counter());
        #[cfg(not(any(target_os = "macos", windows)))]
        Self::Timer
    }

    /// A native sequence number is enough to ignore the existing selection.
    /// Mark it even when reading the clipboard itself would fail or prompt.
    pub fn mark_current(&mut self) -> bool {
        match self {
            #[cfg(any(target_os = "macos", windows))]
            Self::Counter(previous) => {
                *previous = counter();
                true
            }
            #[cfg(not(any(target_os = "macos", windows)))]
            _ => false,
        }
    }

    pub async fn wait(&mut self, retry: bool) {
        if retry {
            sleep(Duration::from_millis(400)).await;
            return;
        }
        loop {
            match self {
                #[cfg(target_os = "linux")]
                Self::Wayland(source) => {
                    if source.events.recv().await.is_some() {
                        return;
                    }
                    *self = Self::Timer;
                }
                #[cfg(target_os = "linux")]
                Self::X11(source) => {
                    sleep(Duration::from_millis(80)).await;
                    match source.changed() {
                        Ok(true) => return,
                        Ok(false) => {}
                        Err(_) => *self = Self::Timer,
                    }
                }
                #[cfg(any(target_os = "macos", windows))]
                Self::Counter(previous) => {
                    sleep(Duration::from_millis(150)).await;
                    let now = counter();
                    if now != *previous {
                        *previous = now;
                        return;
                    }
                }
                #[cfg(not(any(target_os = "macos", windows)))]
                Self::Timer => {
                    sleep(Duration::from_millis(400)).await;
                    return;
                }
            }
        }
    }
}
