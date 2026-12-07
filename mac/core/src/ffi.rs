//! C ABI for the Swift app: two functions and one header.

use std::ffi::{c_char, CStr, CString};

/// Run a request document and return a newly allocated response string.
/// The caller owns the result and must release it with `ytmd_free`.
///
/// Never returns null and never unwinds across the boundary: a panic becomes
/// an error envelope so the app shows a message instead of disappearing.
#[no_mangle]
pub extern "C" fn ytmd_call(request: *const c_char) -> *mut c_char {
    let raw = if request.is_null() {
        String::new()
    } else {
        // Safety: the caller passes a NUL-terminated UTF-8 string.
        unsafe { CStr::from_ptr(request) }
            .to_string_lossy()
            .into_owned()
    };
    let response = std::panic::catch_unwind(|| crate::call(&raw)).unwrap_or_else(|_| {
        r#"{"ok":false,"error":{"code":"internal","message":"The engine stopped unexpectedly. Nothing was changed."}}"#.to_string()
    });
    CString::new(response).unwrap_or_default().into_raw()
}

/// Release a string returned by `ytmd_call`.
#[no_mangle]
pub extern "C" fn ytmd_free(pointer: *mut c_char) {
    if pointer.is_null() {
        return;
    }
    // Safety: the pointer came from `CString::into_raw` above.
    unsafe {
        drop(CString::from_raw(pointer));
    }
}

/// Static engine version string. Must not be freed.
#[no_mangle]
pub extern "C" fn ytmd_version() -> *const c_char {
    static VERSION: std::sync::OnceLock<CString> = std::sync::OnceLock::new();
    VERSION
        .get_or_init(|| CString::new(crate::VERSION).unwrap_or_default())
        .as_ptr()
}
