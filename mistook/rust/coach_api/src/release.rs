//! Giving memory back to the system.
//!
//! Memory that was freed stays with the allocator, which keeps it for later.
//! After a model of a hundred megabytes that is most of what unloading it
//! was for: measured on Linux, 60 to 110 MB stayed in the process.

/// Asks the allocator to return the memory nothing uses. Takes a few
/// milliseconds, and does nothing where there is no way to ask.
pub(crate) fn unused_memory() {
    #[cfg(all(target_os = "linux", target_env = "gnu"))]
    // SAFETY: it takes no pointers and may be called from any thread.
    unsafe {
        libc::malloc_trim(0);
    }

    // Looked up at run time: Android has it from version 8 on, and the app
    // also runs on 7.
    #[cfg(target_os = "android")]
    // SAFETY: `mallopt` has had this signature since it was added, may be
    // called from any thread, and ignores options it does not know.
    unsafe {
        const M_PURGE: libc::c_int = -101;
        let f = libc::dlsym(libc::RTLD_DEFAULT, c"mallopt".as_ptr());
        if !f.is_null() {
            let mallopt: extern "C" fn(libc::c_int, libc::c_int) -> libc::c_int = std::mem::transmute(f);
            mallopt(M_PURGE, 0);
        }
    }

    #[cfg(target_vendor = "apple")]
    // SAFETY: null and zero stand for every zone and as much as possible.
    unsafe {
        let f = libc::dlsym(libc::RTLD_DEFAULT, c"malloc_zone_pressure_relief".as_ptr());
        if !f.is_null() {
            let relieve: extern "C" fn(*mut libc::c_void, libc::size_t) -> libc::size_t = std::mem::transmute(f);
            relieve(std::ptr::null_mut(), 0);
        }
    }
}
