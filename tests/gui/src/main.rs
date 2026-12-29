use std::{
    sync::Arc,
    time::{Duration, Instant},
};

use windows::Win32::{Foundation::HWND, UI::WindowsAndMessaging::IsWindowVisible};
use winit::{
    application::ApplicationHandler,
    dpi::{PhysicalPosition, PhysicalSize},
    event::{ElementState, WindowEvent},
    event_loop::{ActiveEventLoop, ControlFlow, EventLoop},
    raw_window_handle::{HasWindowHandle, RawWindowHandle},
    window::{Window, WindowId, WindowLevel},
};

const SMALL: PhysicalSize<u32> = PhysicalSize::new(544, 640);
const PERIOD: Duration = Duration::from_millis(100);
const TICKS: u32 = 300;

struct Pane {
    window: Arc<Window>,
    surface: wgpu::Surface<'static>,
    config: wgpu::SurfaceConfiguration,
}

struct Probe {
    panes: Vec<Pane>,
    instance: wgpu::Instance,
    adapter: wgpu::Adapter,
    device: wgpu::Device,
    queue: wgpu::Queue,
    next: Instant,
    ticks: u32,
    closed: u32,
    resized: bool,
    reopened: bool,
    keys: u32,
    moves: u32,
    submitted: Vec<Instant>,
}

impl Probe {
    fn new(backends: wgpu::Backends) -> Self {
        let instance = wgpu::Instance::new(&wgpu::InstanceDescriptor {
            backends,
            flags: wgpu::InstanceFlags::empty(),
            ..Default::default()
        });
        let adapter = instance
            .enumerate_adapters(backends)
            .into_iter()
            .find(|a| {
                matches!(
                    a.get_info().device_type,
                    wgpu::DeviceType::DiscreteGpu
                        | wgpu::DeviceType::IntegratedGpu
                        | wgpu::DeviceType::VirtualGpu
                )
            })
            .expect("no hardware adapter");
        println!("adapter={:?}", adapter.get_info());
        let (device, queue) =
            pollster::block_on(adapter.request_device(&Default::default())).unwrap();
        Self {
            panes: Vec::new(),
            instance,
            adapter,
            device,
            queue,
            next: Instant::now(),
            ticks: 0,
            closed: 0,
            resized: false,
            reopened: false,
            keys: 0,
            moves: 0,
            submitted: Vec::with_capacity(TICKS as usize),
        }
    }

    fn open(&mut self, event_loop: &ActiveEventLoop, x: i32) {
        let attrs = Window::default_attributes()
            .with_title("Core wgpu")
            .with_decorations(false)
            .with_window_level(WindowLevel::AlwaysOnTop)
            .with_position(PhysicalPosition::new(x, 48))
            .with_inner_size(PhysicalSize::new(608, 704));
        let window = Arc::new(event_loop.create_window(attrs).unwrap());
        // The previous backend can leave the guest console in the foreground.
        window.focus_window();
        window
            .set_cursor_position(PhysicalPosition::new(304, 352))
            .unwrap();
        let RawWindowHandle::Win32(raw) = window.window_handle().unwrap().as_raw() else {
            panic!("expected Win32 window");
        };
        // The winit window owns this HWND and remains alive through surface teardown.
        assert!(unsafe { IsWindowVisible(HWND(raw.hwnd.get() as _)) }.as_bool());
        let surface = self.instance.create_surface(window.clone()).unwrap();
        let size = window.inner_size();
        let mut config = surface
            .get_default_config(&self.adapter, size.width, size.height)
            .unwrap();
        config.present_mode = wgpu::PresentMode::Fifo;
        surface.configure(&self.device, &config);
        self.panes.push(Pane {
            window,
            surface,
            config,
        });
    }

    fn draw(&mut self) {
        assert_eq!(self.panes.len(), 2);
        for (index, pane) in self.panes.iter_mut().enumerate() {
            let size = pane.window.inner_size();
            if (size.width, size.height) != (pane.config.width, pane.config.height) {
                pane.config.width = size.width;
                pane.config.height = size.height;
                pane.surface.configure(&self.device, &pane.config);
                self.resized |= index == 0 && self.ticks >= 10 && size == SMALL;
            }
            let color = if self.ticks as usize % 2 == index {
                wgpu::Color::RED
            } else {
                wgpu::Color::BLUE
            };
            let frame = pane.surface.get_current_texture().unwrap();
            let view = frame.texture.create_view(&Default::default());
            let mut encoder = self.device.create_command_encoder(&Default::default());
            encoder.begin_render_pass(&wgpu::RenderPassDescriptor {
                color_attachments: &[Some(wgpu::RenderPassColorAttachment {
                    view: &view,
                    depth_slice: None,
                    resolve_target: None,
                    ops: wgpu::Operations {
                        load: wgpu::LoadOp::Clear(color),
                        store: wgpu::StoreOp::Store,
                    },
                })],
                ..Default::default()
            });
            self.queue.submit([encoder.finish()]);
            pane.window.pre_present_notify();
            frame.present();
        }
    }
}

impl ApplicationHandler for Probe {
    fn resumed(&mut self, event_loop: &ActiveEventLoop) {
        self.open(event_loop, 16);
        self.open(event_loop, 656);
        self.next = Instant::now();
    }

    fn window_event(&mut self, event_loop: &ActiveEventLoop, _: WindowId, event: WindowEvent) {
        match event {
            WindowEvent::KeyboardInput {
                event,
                is_synthetic: false,
                ..
            } if event.state == ElementState::Pressed => self.keys += 1,
            WindowEvent::CursorMoved { .. } => self.moves += 1,
            WindowEvent::Destroyed => {
                self.closed += 1;
                // winit posts destruction asynchronously on Windows. Reopen only after WM_DESTROY.
                if self.closed == 1 && self.ticks == 20 {
                    self.open(event_loop, 656);
                    self.reopened = true;
                } else if self.closed == 3 {
                    event_loop.exit();
                }
            }
            WindowEvent::CloseRequested => panic!("unexpected close"),
            _ => {}
        }
    }

    fn about_to_wait(&mut self, event_loop: &ActiveEventLoop) {
        if Instant::now() >= self.next {
            if self.ticks == TICKS {
                self.device.poll(wgpu::PollType::Wait).unwrap();
                self.panes.clear();
                event_loop.set_control_flow(ControlFlow::Wait);
                return;
            }
            if self.ticks == 10 {
                let _ = self.panes[0].window.request_inner_size(SMALL);
            }
            self.next = Instant::now() + PERIOD;
            self.draw();
            self.submitted.push(Instant::now());
            self.ticks += 1;
            if self.ticks == 20 {
                self.device.poll(wgpu::PollType::Wait).unwrap();
                self.panes.pop();
            }
        }
        event_loop.set_control_flow(ControlFlow::WaitUntil(self.next));
    }
}

fn main() {
    let start = Instant::now();
    let backend = std::env::args().nth(1).expect("usage: gui dx12|vulkan");
    let mut probe = Probe::new(match backend.as_str() {
        "vulkan" => wgpu::Backends::VULKAN,
        "dx12" => wgpu::Backends::DX12,
        _ => panic!("usage: gui dx12|vulkan"),
    });
    EventLoop::new().unwrap().run_app(&mut probe).unwrap();
    let mut intervals: Vec<_> = probe
        .submitted
        .windows(2)
        .map(|pair| (pair[1] - pair[0]).as_micros())
        .collect();
    intervals.sort_unstable();
    println!(
        "pairs={} first_pair_us={} span_us={} pair_p50_us={} pair_p95_us={}",
        probe.submitted.len(),
        (probe.submitted[0] - start).as_micros(),
        (*probe.submitted.last().unwrap() - probe.submitted[0]).as_micros(),
        intervals[intervals.len() / 2],
        intervals[intervals.len() * 95 / 100],
    );
    let report = format!(
        "backend={backend} hardware=1 keys={} moves={} resize={} reopen={} frames={}",
        probe.keys,
        probe.moves,
        u8::from(probe.resized),
        u8::from(probe.reopened),
        probe.ticks * 2,
    );
    let passed = probe.ticks == TICKS
        && probe.closed == 3
        && probe.resized
        && probe.reopened
        && probe.keys > 0
        && probe.moves > 0;
    drop(probe);
    assert!(passed, "FAIL {report}");
    println!("PASS {report}");
}
