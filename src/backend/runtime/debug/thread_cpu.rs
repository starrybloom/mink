//! Per-thread CPU time of the debuggee, read from macOS while profiling.
//!
//! The runtime's sample profiler reports a sleeping thread the same way as a
//! running one, so each sample is weighted by how much of the short window
//! around it the thread really spent on a CPU (#998). A thread that both works
//! and sleeps inside one window has its time spread over both.

use std::collections::{HashMap, VecDeque};

/// Shortest window between two readings.
const WINDOW_MS: u64 = 50;
/// A sample this far past the newest window still belongs to it.
const LATE_SAMPLE_MS: u64 = 2 * WINDOW_MS;
/// Windows kept per thread; samples arrive well within this.
const MAX_WINDOWS: usize = 600;
const MAX_THREADS: usize = 4096;
/// A longer gap between two samples of a thread is not sampling time.
const MAX_SAMPLE_GAP_MS: u64 = 20;
/// `proc_info` flavors absent from `libc`.
const PROC_PIDTHREADID64INFO: libc::c_int = 15;
const PROC_PIDLISTTHREADIDS: libc::c_int = 28;

#[derive(Clone, Copy)]
struct Window {
    start_ms: u64,
    end_ms: u64,
    share: f32,
}

struct Thread {
    read_ms: u64,
    cpu_ns: u64,
    windows: VecDeque<Window>,
    sampled_ms: Option<u64>,
}

pub(crate) struct ThreadCpuTracker {
    pid: i32,
    ids: Vec<u64>,
    threads: HashMap<u64, Thread>,
    polled_ms: Option<u64>,
}

impl ThreadCpuTracker {
    pub(crate) fn new(pid: u32) -> Self {
        Self {
            pid: pid as i32,
            ids: vec![0; MAX_THREADS],
            threads: HashMap::new(),
            polled_ms: None,
        }
    }

    /// Reads every thread once per window. `now_ms` is on the sample clock.
    pub(crate) fn poll(&mut self, now_ms: u64) {
        if self
            .polled_ms
            .is_some_and(|last| now_ms < last.saturating_add(WINDOW_MS))
        {
            return;
        }
        self.polled_ms = Some(now_ms);
        let capacity = std::mem::size_of_val(self.ids.as_slice()) as libc::c_int;
        // SAFETY: the kernel writes at most `capacity` bytes into `ids`.
        let written = unsafe {
            libc::proc_pidinfo(
                self.pid,
                PROC_PIDLISTTHREADIDS,
                0,
                self.ids.as_mut_ptr().cast(),
                capacity,
            )
        };
        let count = usize::try_from(written).unwrap_or(0) / std::mem::size_of::<u64>();
        for index in 0..count.min(self.ids.len()) {
            let id = self.ids[index];
            if let Some(cpu_ns) = thread_cpu_ns(self.pid, id) {
                self.record(id, now_ms, cpu_ns);
            }
        }
        // Forget exited threads once no late sample can still refer to them.
        let horizon = WINDOW_MS * MAX_WINDOWS as u64;
        self.threads
            .retain(|_, thread| now_ms.saturating_sub(thread.read_ms) <= horizon);
    }

    fn record(&mut self, id: u64, now_ms: u64, cpu_ns: u64) {
        let Some(thread) = self.threads.get_mut(&id) else {
            self.threads.insert(
                id,
                Thread {
                    read_ms: now_ms,
                    cpu_ns,
                    windows: VecDeque::new(),
                    sampled_ms: None,
                },
            );
            return;
        };
        let wall_ns = now_ms.saturating_sub(thread.read_ms) as f64 * 1_000_000.0;
        if wall_ns > 0.0 {
            let share = (cpu_ns.saturating_sub(thread.cpu_ns) as f64 / wall_ns).min(1.0);
            if thread.windows.len() == MAX_WINDOWS {
                thread.windows.pop_front();
            }
            thread.windows.push_back(Window {
                start_ms: thread.read_ms,
                end_ms: now_ms,
                share: share as f32,
            });
            thread.read_ms = now_ms;
            thread.cpu_ns = cpu_ns;
        }
    }

    /// CPU time a sample of the thread at `at_ms` stands for: the time since
    /// its previous sample (the sampler runs slower than its nominal
    /// interval) times its share of a CPU. `None` when it used none.
    pub(crate) fn sample_cpu_ms(&mut self, id: u64, at_ms: u64, nominal_ms: f64) -> Option<f64> {
        let share = self.share(id, at_ms)?;
        let thread = self.threads.get_mut(&id)?;
        let gap = thread
            .sampled_ms
            .replace(at_ms)
            .map(|previous| at_ms.saturating_sub(previous))
            .filter(|gap| *gap <= MAX_SAMPLE_GAP_MS)
            .map_or(nominal_ms, |gap| gap as f64);
        Some(gap * share).filter(|cpu_ms| *cpu_ms > 0.0)
    }

    /// Share of a CPU the thread used around `at_ms`, or `None` when its time
    /// was not read then.
    fn share(&self, id: u64, at_ms: u64) -> Option<f64> {
        let windows = &self.threads.get(&id)?.windows;
        let newest = windows.back()?;
        if at_ms >= newest.end_ms {
            return (at_ms - newest.end_ms <= LATE_SAMPLE_MS).then_some(f64::from(newest.share));
        }
        windows
            .iter()
            .rev()
            .find(|window| window.start_ms <= at_ms)
            .map(|window| f64::from(window.share))
    }
}

fn thread_cpu_ns(pid: i32, thread_id: u64) -> Option<u64> {
    let mut info = std::mem::MaybeUninit::<libc::proc_threadinfo>::zeroed();
    let size = std::mem::size_of::<libc::proc_threadinfo>() as libc::c_int;
    // SAFETY: `info` is `size` bytes, and is read only after a full write.
    let written = unsafe {
        libc::proc_pidinfo(
            pid,
            PROC_PIDTHREADID64INFO,
            thread_id,
            info.as_mut_ptr().cast(),
            size,
        )
    };
    if written != size {
        return None;
    }
    // SAFETY: the kernel filled the whole structure.
    let info = unsafe { info.assume_init() };
    Some(info.pth_user_time.saturating_add(info.pth_system_time))
}
