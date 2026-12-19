use super::Result;
use std::collections::VecDeque;
use std::{
    mem::{size_of, zeroed},
    ptr,
};
use windows_sys::Win32::Media::Audio::*;

const SIZE: u32 = size_of::<WAVEHDR>() as u32;
const FORMAT: WAVEFORMATEX = WAVEFORMATEX {
    wFormatTag: 1,
    nChannels: 1,
    nSamplesPerSec: 24000,
    nAvgBytesPerSec: 48000,
    nBlockAlign: 2,
    wBitsPerSample: 16,
    cbSize: 0,
};
pub struct Mic {
    handle: HWAVEIN,
    buffers: Vec<(Box<WAVEHDR>, Box<[u8; 1920]>)>,
    index: usize,
}

// Keep both allocations stable until WinMM returns the header.
struct OutputBuffer {
    header: Box<WAVEHDR>,
    samples: Vec<u8>,
}

pub struct Speaker {
    handle: HWAVEOUT,
    queue: VecDeque<OutputBuffer>,
    queued_bytes: usize,
}

impl Speaker {
    pub fn open() -> Result<Self> {
        let mut handle = ptr::null_mut();
        if unsafe { waveOutOpen(&mut handle, WAVE_MAPPER, &FORMAT, 0, 0, 0) } != 0 {
            return Err("无法打开默认扬声器，已切换到文字回复");
        }
        Ok(Self {
            handle,
            queue: VecDeque::new(),
            queued_bytes: 0,
        })
    }

    pub fn play(&mut self, mut samples: Vec<u8>) -> Result<()> {
        let error = "语音播放中断，已切换到文字回复";
        unsafe {
            while let Some(front) = self.queue.front_mut() {
                let h = &raw mut *front.header;
                if ptr::read_volatile(ptr::addr_of!((*h).dwFlags).cast::<u8>()) & 1 == 0 {
                    break;
                }
                if waveOutUnprepareHeader(self.handle, h, SIZE) != 0 {
                    return Err(error);
                }
                self.queued_bytes -= front.samples.len();
                self.queue.pop_front();
            }
            if samples.is_empty()
                || !samples.len().is_multiple_of(2)
                || self.queued_bytes + samples.len() > 4 * 48000
                || self.queue.len() >= 512
            {
                return Err(error);
            }
            let mut header = Box::new(WAVEHDR {
                lpData: samples.as_mut_ptr(),
                dwBufferLength: samples.len() as u32,
                ..zeroed()
            });
            let h = &raw mut *header;
            if waveOutPrepareHeader(self.handle, h, SIZE) != 0 {
                return Err(error);
            }
            self.queued_bytes += samples.len();
            self.queue.push_back(OutputBuffer { header, samples });
            if waveOutWrite(self.handle, h, SIZE) != 0 {
                return Err(error);
            }
        }
        Ok(())
    }
}

impl Drop for Speaker {
    fn drop(&mut self) {
        unsafe {
            waveOutReset(self.handle);
            for mut buffer in self.queue.drain(..) {
                if waveOutUnprepareHeader(self.handle, &mut *buffer.header, SIZE) != 0 {
                    std::mem::forget(buffer);
                }
            }
            waveOutClose(self.handle);
        }
    }
}

#[test]
#[ignore = "plays only silent PCM through the default output device"]
fn silent_playback() {
    let mut speaker = Speaker::open().unwrap();
    for _ in 0..4 {
        speaker.play(vec![0; 1920]).unwrap();
    }
    assert!(speaker.play(vec![0; 3]).is_err());
}
impl Mic {
    pub fn start() -> Result<Self> {
        unsafe {
            let mut handle = ptr::null_mut();
            if waveInOpen(&mut handle, WAVE_MAPPER, &FORMAT, 0, 0, 0) != 0 {
                return Err("无法打开默认麦克风，请检查录音权限");
            }
            let mut m = Self {
                handle,
                buffers: Vec::new(),
                index: 0,
            };
            for _ in 0..16 {
                let mut data = Box::new([0; 1920]);
                let mut h = Box::new(WAVEHDR {
                    lpData: data.as_mut_ptr(),
                    dwBufferLength: 1920,
                    ..zeroed()
                });
                if waveInPrepareHeader(handle, &mut *h, SIZE) != 0 {
                    return Err("录音初始化失败");
                }
                let hp = &mut *h as *mut _;
                m.buffers.push((h, data));
                if waveInAddBuffer(handle, hp, SIZE) != 0 {
                    return Err("麦克风缓冲失败");
                }
            }
            if waveInStart(handle) != 0 {
                return Err("麦克风启动失败");
            }
            Ok(m)
        }
    }
    pub fn frame(&mut self) -> Result<Option<Vec<u8>>> {
        let (header, data) = &mut self.buffers[self.index];
        unsafe {
            let h = &raw mut **header;
            // WinMM headers are packed. Inspect the low byte of dwFlags.
            if ptr::read_volatile(ptr::addr_of!((*h).dwFlags).cast::<u8>()) & 1 == 0 {
                return Ok(None);
            }
            let n = (*h).dwBytesRecorded as usize;
            if n == 0 || n > data.len() {
                return Err("录音设备已断开");
            }
            let pcm = data[..n].to_vec();
            (*h).dwBytesRecorded = 0;
            if waveInAddBuffer(self.handle, h, SIZE) != 0 {
                return Err("麦克风录音中断");
            }
            self.index = (self.index + 1) % self.buffers.len();
            Ok(Some(pcm))
        }
    }
}
impl Drop for Mic {
    fn drop(&mut self) {
        unsafe {
            waveInReset(self.handle);
            for (mut h, data) in self.buffers.drain(..) {
                if waveInUnprepareHeader(self.handle, &mut *h, SIZE) != 0 {
                    // A faulty driver may still own this memory.
                    std::mem::forget((h, data));
                }
            }
            waveInClose(self.handle);
        }
    }
}
#[test]
#[ignore = "queries the default recording device without opening it"]
fn format_supported() {
    assert_eq!(
        unsafe { waveInOpen(ptr::null_mut(), WAVE_MAPPER, &FORMAT, 0, 0, 1) },
        0
    )
}
