//! One gain stage per private Core Audio device. Only the audio thread touches
//! the ramp. UI communication uses lock-free 32-bit atomics, even during drags.
use std::cell::UnsafeCell;
use std::ffi::c_void;
use std::sync::atomic::{AtomicU32, Ordering::Relaxed};

#[repr(C)]
pub struct Buffer {
    channels: u32,
    bytes: u32,
    data: *mut f32,
}

// A variable-length AudioBufferList, restricted to exactly one stereo buffer.
#[repr(C)]
pub struct List {
    count: u32,
    first: Buffer,
}

struct Ramp {
    current: f32,
    target: f32,
    left: u32,
    frames: u32,
}

impl Ramp {
    fn process(&mut self, gain: f32, input: &[f32], output: &mut [f32]) {
        if gain != self.target {
            self.target = gain;
            self.left = self.frames;
        }
        let (input_frames, _) = input.as_chunks::<2>();
        let (output_frames, _) = output.as_chunks_mut::<2>();
        for (src, dst) in input_frames.iter().zip(output_frames) {
            if self.left > 0 {
                self.current += (self.target - self.current) / self.left as f32;
                self.left -= 1;
            }
            dst[0] = src[0] * self.current;
            dst[1] = src[1] * self.current;
        }
    }
}

pub struct Channel {
    gain: AtomicU32,
    health: AtomicU32,
    peaks: std::sync::atomic::AtomicU64,
    ramp: UnsafeCell<Ramp>,
}

fn limit(level: f32) -> f32 {
    if level.is_finite() {
        level.clamp(0., 1.)
    } else {
        0.
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn bm_create(level: f32, frames: u32) -> *mut Channel {
    let level = limit(level);
    Box::into_raw(Box::new(Channel {
        gain: AtomicU32::new(level.to_bits()),
        health: AtomicU32::new(0),
        peaks: std::sync::atomic::AtomicU64::new(0),
        ramp: UnsafeCell::new(Ramp {
            current: level,
            target: level,
            left: 0,
            frames: frames.max(1),
        }),
    }))
}

/// # Safety
/// State must be live until this call returns.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn bm_set(state: *const Channel, level: f32) {
    unsafe { &*state }
        .gain
        .store(limit(level).to_bits(), Relaxed);
}

/// # Safety
/// State must be live until this call returns. Returns 0 while starting,
/// a changing heartbeat during playback, or UINT32_MAX on format mismatch.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn bm_health(state: *const Channel) -> u32 {
    unsafe { &*state }.health.load(Relaxed)
}

/// # Safety
/// State must be live. High word is input peak, low word is output peak.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn bm_peaks(state: *const Channel) -> u64 {
    unsafe { &*state }.peaks.load(Relaxed)
}

/// # Safety
/// Call exactly once after unregistering the device callback and ending UI use.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn bm_destroy(state: *mut Channel) {
    drop(unsafe { Box::from_raw(state) });
}

/// # Safety
/// Core Audio supplies separate, aligned, valid buffers and serializes calls
/// per IOProc. Register each live state with just one IOProc.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn bm_render(
    _device: u32,
    _now: *const c_void,
    input: *const List,
    _in_time: *const c_void,
    output: *mut List,
    _out_time: *const c_void,
    state: *const Channel,
) -> i32 {
    let channel = unsafe { &*state };
    let fail = || {
        channel.health.store(u32::MAX, Relaxed);
        0
    };
    // Read the count before accessing the flexible array member.
    if unsafe { (*input).count != 1 || (*output).count != 1 } {
        return fail();
    }
    let (src, dst) = unsafe { (&(*input).first, &(*output).first) };
    if src.channels != 2
        || dst.channels != 2
        || src.bytes != dst.bytes
        || src.bytes == 0
        || !src.bytes.is_multiple_of(8)
        || src.data.is_null()
        || dst.data.is_null()
        || src.data == dst.data
    {
        return fail();
    }
    let len = src.bytes as usize / 4;
    let gain = f32::from_bits(channel.gain.load(Relaxed));
    unsafe {
        let input = std::slice::from_raw_parts(src.data, len);
        let output = std::slice::from_raw_parts_mut(dst.data, len);
        (*channel.ramp.get()).process(gain, input, output);
        let peak = |samples: &[f32]| -> u64 {
            samples
                .iter()
                .fold(0.0_f32, |max, x| max.max(x.abs()))
                .to_bits() as u64
        };
        channel
            .peaks
            .store((peak(input) << 32) | peak(output), Relaxed);
    }
    let tick = channel.health.load(Relaxed);
    if tick != u32::MAX {
        channel.health.store((tick % (u32::MAX - 1)) + 1, Relaxed);
    }
    0
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::ptr::null;

    fn render(state: *const Channel, src: &mut [f32], dst: &mut [f32]) {
        fn list(slice: &mut [f32]) -> List {
            List {
                count: 1,
                first: Buffer {
                    channels: 2,
                    bytes: std::mem::size_of_val(slice) as u32,
                    data: slice.as_mut_ptr(),
                },
            }
        }
        unsafe {
            bm_render(0, null(), &list(src), null(), &mut list(dst), null(), state);
        }
    }

    #[test]
    fn independent_stereo_and_mute() {
        let a = bm_create(0.5, 2);
        let b = bm_create(0., 2);
        let mut src = [0.8, -0.6];
        let mut dst = [0.; 2];
        render(a, &mut src, &mut dst);
        assert_eq!(dst, [0.4, -0.3]);
        render(b, &mut src, &mut dst);
        assert_eq!(dst, [0., 0.]);
        assert_eq!(unsafe { bm_health(a) }, 1);
        unsafe {
            bm_destroy(a);
            bm_destroy(b);
        }
    }

    #[test]
    fn ramps_span_callbacks_and_preserve_balance() {
        let a = bm_create(1., 4);
        unsafe { bm_set(a, 0.) };
        for factor in [0.75, 0.5, 0.25, 0., 0.] {
            let mut dst = [1.; 2];
            render(a, &mut [1., -1.], &mut dst);
            assert_eq!(dst, [factor, -factor]);
        }
        unsafe { bm_set(a, 1.) };
        let mut dst = [0.; 8];
        render(a, &mut [1.; 8], &mut dst);
        assert_eq!(dst, [0.25, 0.25, 0.5, 0.5, 0.75, 0.75, 1., 1.]);
        unsafe { bm_destroy(a) };
    }

    #[test]
    fn bad_format_sticks_until_rebuilt() {
        let a = bm_create(0.5, 1);
        let mut dst = [0.; 2];
        render(a, &mut [1.; 4], &mut dst);
        assert_eq!(dst, [0.; 2]);
        render(a, &mut [1.; 2], &mut dst);
        assert_eq!(unsafe { bm_health(a) }, u32::MAX);
        unsafe { bm_destroy(a) };
    }

    #[test]
    fn never_amplifies() {
        assert_eq!(limit(-1.), 0.);
        assert_eq!(limit(2.), 1.);
        assert_eq!(limit(f32::NAN), 0.);
    }
}
