//! Android: hand iroh the Java VM and the app's Context.
//!
//! iroh reads the phone's DNS servers and network interfaces through JNI
//! (`ndk_context`), which an app normally sets up from `JNI_OnLoad`. This
//! library is loaded by `dart:ffi`, not `System.loadLibrary`, so nothing
//! does: without it iroh falls back to public DNS servers, which a VPN or a
//! hotel Wi-Fi may block. Here the VM comes from `JNI_GetCreatedJavaVMs` and
//! the Context from `ActivityThread.currentApplication()`.

use std::{
    ffi::{c_char, c_void},
    sync::OnceLock,
};

use jni::{JavaVM, sys};

unsafe extern "C" {
    fn dlopen(name: *const c_char, flags: i32) -> *mut c_void;
    fn dlsym(handle: *mut c_void, symbol: *const c_char) -> *mut c_void;
}

const RTLD_NOW: i32 = 2;

type GetCreatedVms = unsafe extern "system" fn(*mut *mut sys::JavaVM, sys::jsize, *mut sys::jsize) -> sys::jint;

/// Sets iroh's Android context once per process. Ok(()) when it is set
/// (now or earlier), else why not.
pub fn install() -> &'static Result<(), String> {
    static DONE: OnceLock<Result<(), String>> = OnceLock::new();
    DONE.get_or_init(|| {
        let vm = java_vm()?;
        let ctx = app_context(vm)?;
        // SAFETY: the VM lives as long as the process, and `ctx` is a global
        // reference that is never released.
        unsafe { iroh::dns::install_android_jni_context(vm.cast(), ctx) };
        Ok(())
    })
}

fn java_vm() -> Result<*mut sys::JavaVM, String> {
    // libnativehelper exports it to apps from Android 12; libart before.
    for lib in [c"libnativehelper.so", c"libart.so"] {
        let h = unsafe { dlopen(lib.as_ptr(), RTLD_NOW) };
        if h.is_null() {
            continue;
        }
        let f = unsafe { dlsym(h, c"JNI_GetCreatedJavaVMs".as_ptr()) };
        if f.is_null() {
            continue;
        }
        let f: GetCreatedVms = unsafe { std::mem::transmute(f) };
        let (mut vm, mut n) = (std::ptr::null_mut(), 0);
        if unsafe { f(&mut vm, 1, &mut n) } == sys::JNI_OK && n > 0 && !vm.is_null() {
            return Ok(vm);
        }
    }
    Err("no Java VM found".into())
}

fn app_context(raw: *mut sys::JavaVM) -> Result<*mut c_void, String> {
    let vm = unsafe { JavaVM::from_raw(raw) }.map_err(|e| e.to_string())?;
    let mut env = vm.attach_current_thread().map_err(|e| e.to_string())?;
    let app = env
        .call_static_method(
            "android/app/ActivityThread",
            "currentApplication",
            "()Landroid/app/Application;",
            &[],
        )
        .and_then(|v| v.l());
    let app = match app {
        Ok(a) if !a.is_null() => a,
        Ok(_) => return Err("no Application yet".into()),
        Err(e) => {
            let _ = env.exception_clear();
            return Err(format!("currentApplication: {e}"));
        }
    };
    let g = env.new_global_ref(app).map_err(|e| e.to_string())?;
    let ctx = g.as_obj().as_raw();
    // Kept for the life of the process, as ndk_context requires.
    std::mem::forget(g);
    Ok(ctx.cast())
}
