//! One persistent runtime per mobile process, shared by UI and native extensions.
pub mod api;
#[cfg(not(target_env = "ohos"))]
mod frb_generated;

#[cfg(target_env = "ohos")]
mod ohos {
    use std::ffi::{CStr, CString, c_char};
    #[unsafe(no_mangle)]
    pub unsafe extern "C" fn cliport_invoke(payload: *const c_char) -> *mut c_char {
        if payload.is_null() {
            return std::ptr::null_mut();
        }
        // SAFETY: the N-API wrapper owns this NUL-terminated input for the duration of the call.
        let payload = unsafe { CStr::from_ptr(payload) }
            .to_string_lossy()
            .into_owned();
        let result = std::panic::catch_unwind(|| super::api::invoke(payload))
            .unwrap_or_else(|_| r#"{"error":"native runtime failed"}"#.into());
        CString::new(result).unwrap().into_raw()
    }

    #[unsafe(no_mangle)]
    pub unsafe extern "C" fn cliport_free(value: *mut c_char) {
        if !value.is_null() {
            // SAFETY: the wrapper calls this once per result allocated by cliport_invoke.
            drop(unsafe { CString::from_raw(value) });
        }
    }
}

#[cfg(target_os = "android")]
mod keyboard {
    use jni::{
        JNIEnv,
        objects::{JObject, JString},
        sys::jstring,
    };

    /// The optional IME lives in the UI process and reuses its running engine.
    #[unsafe(no_mangle)]
    pub extern "system" fn Java_dev_sdutwsl_cliport_KeyboardBridge_invoke(
        mut env: JNIEnv,
        _instance: JObject,
        input: JString,
    ) -> jstring {
        let Ok(value) = env.get_string(&input) else {
            return std::ptr::null_mut();
        };
        let payload: String = value.into();
        let result = std::panic::catch_unwind(|| super::api::invoke(payload))
            .unwrap_or_else(|_| r#"{"error":"native runtime failed"}"#.into());
        env.new_string(result)
            .map(|s| s.into_raw())
            .unwrap_or(std::ptr::null_mut())
    }
}
