//! Bounded, original Rust adapter to KeePassXC's MIT-licensed C estimator.
use std::ffi::{c_char, c_void};
use zeroize::Zeroizing;

const PREFIX_UNITS: usize = 256;
const MAX_SCALARS: usize = 1024;
// A BMP scalar uses at most three UTF-8 bytes for one UTF-16 unit; non-BMP
// scalars use four bytes for two units. Reserve one final zero terminator.
const PREFIX_BYTES: usize = 3 * PREFIX_UNITS + 1;

unsafe extern "C" {
    fn rw_pass_zxcvbn_match(
        password: *const c_char,
        user_dictionary: *const *const c_char,
        info: *mut *mut c_void,
    ) -> f64;
}

pub(super) fn estimate(password: &str) -> f64 {
    if password.is_empty() {
        return 0.0;
    }
    let mut prefix = Zeroizing::new([0u8; PREFIX_BYTES]);
    let mut prefix_units = 0;
    let mut prefix_bytes = 0;
    let mut full_units = 0;
    for (position, ch) in password.chars().enumerate() {
        // Never let the C API silently estimate only text preceding a NUL.
        // Inspect the full input, including the unestimated suffix.
        if position >= MAX_SCALARS || ch == '\0' {
            return 0.0;
        }
        let units = ch.len_utf16();
        full_units += units;
        if prefix_units >= PREFIX_UNITS {
            continue;
        }
        if prefix_units + units > PREFIX_UNITS {
            // QString::left(256).toUtf8() in Qt5 converts a split high surrogate
            // to '?'. Qt6 instead drops it; choose the installed KeePassXC/Qt5
            // behavior explicitly rather than producing invalid UTF-8.
            prefix[prefix_bytes] = b'?';
            prefix_bytes += 1;
            prefix_units = PREFIX_UNITS;
        } else {
            prefix_bytes += ch.encode_utf8(&mut prefix[prefix_bytes..]).len();
            prefix_units += units;
        }
    }
    prefix[prefix_bytes] = 0;
    // SAFETY: prefix is valid UTF-8, contains no interior NUL, and has an explicit
    // zero terminator within its fixed buffer. The C implementation reads this
    // buffer only during the call, uses immutable embedded dictionaries, and
    // with Info=null frees all of its own per-call allocations. No pointers escape.
    let mut bits = unsafe {
        rw_pass_zxcvbn_match(
            prefix.as_ptr().cast(),
            std::ptr::null(),
            std::ptr::null_mut(),
        )
    };
    if !bits.is_finite() || bits < 0.0 {
        return 0.0;
    }
    if full_units > PREFIX_UNITS {
        let average = bits / PREFIX_UNITS as f64;
        bits += average * (full_units - PREFIX_UNITS) as f64;
    }
    if bits.is_finite() {
        bits
    } else {
        0.0
    }
}
