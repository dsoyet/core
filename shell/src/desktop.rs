use std::sync::Arc;
use wgpu::util::DeviceExt;
use windows::{
    Win32::{
        Foundation::{COLORREF, HWND},
        Graphics::Gdi::*,
    },
    core::w,
};
use winit::{
    event_loop::ActiveEventLoop,
    platform::windows::WindowAttributesExtWindows,
    raw_window_handle::{HasWindowHandle, RawWindowHandle},
    window::{Window, WindowLevel},
};

pub struct Desktop {
    pub hwnd: HWND,
    window: Arc<Window>,
    surface: wgpu::Surface<'static>,
    config: wgpu::SurfaceConfiguration,
    device: wgpu::Device,
    queue: wgpu::Queue,
    label: wgpu::Buffer,
}

const WIDTH: u32 = 512; // Align texel rows for buffer copies.
const HEIGHT: u32 = 64;

// Rasterize only the static launcher hint once using the system font.
// The desktop itself is a hardware swap chain, never a GDI blit or readback.
fn label(text: &str, bgra: bool) -> Vec<u8> {
    let info = BITMAPINFO {
        bmiHeader: BITMAPINFOHEADER {
            biSize: size_of::<BITMAPINFOHEADER>() as u32,
            biWidth: WIDTH as i32,
            biHeight: -(HEIGHT as i32),
            biPlanes: 1,
            biBitCount: 32,
            ..Default::default()
        },
        ..Default::default()
    };
    // The top-down, 32-bit DIB has a stride of WIDTH * 4. Flush before
    // reading its bits and release it only after copying the bytes.
    unsafe {
        let mut bits = std::ptr::null_mut();
        let bitmap = CreateDIBSection(None, &info, DIB_RGB_COLORS, &mut bits, None, 0).unwrap();
        let dc = CreateCompatibleDC(None);
        assert!(!dc.is_invalid());
        let font = CreateFontW(-18, 0, 0, 0, 500, 0, 0, 0, 0, 0, 0, 4, 0, w!("Segoe UI"));
        SelectObject(dc, bitmap);
        SelectObject(dc, font);
        let mut rect = windows::Win32::Foundation::RECT {
            right: WIDTH as i32,
            bottom: HEIGHT as i32,
            ..Default::default()
        };
        SetDCBrushColor(dc, COLORREF(0x493625));
        FillRect(dc, &rect, HBRUSH(GetStockObject(DC_BRUSH).0));
        SetBkMode(dc, TRANSPARENT);
        SetTextColor(dc, COLORREF(0xfaf4ed));
        let mut text: Vec<_> = text.encode_utf16().collect();
        DrawTextW(
            dc,
            &mut text,
            &mut rect,
            DT_CENTER | DT_SINGLELINE | DT_VCENTER | DT_NOPREFIX,
        );
        let _ = GdiFlush();
        let mut bytes =
            std::slice::from_raw_parts(bits.cast::<u8>(), (WIDTH * HEIGHT * 4) as usize).to_vec();
        let _ = DeleteDC(dc);
        let _ = DeleteObject(bitmap);
        let _ = DeleteObject(font);
        for pixel in bytes.as_chunks_mut::<4>().0 {
            pixel[3] = 255;
            if !bgra {
                pixel.swap(0, 2);
            }
        }
        bytes
    }
}

impl Desktop {
    pub fn new(event_loop: &ActiveEventLoop, backend: &str, hint: &str) -> Self {
        let monitor = event_loop.primary_monitor().expect("no primary monitor");
        let attrs = Window::default_attributes()
            .with_title("Core")
            .with_decorations(false)
            .with_resizable(false)
            .with_drag_and_drop(false)
            .with_window_level(WindowLevel::AlwaysOnBottom)
            .with_position(monitor.position())
            .with_inner_size(monitor.size());
        let window = Arc::new(event_loop.create_window(attrs).unwrap());
        let RawWindowHandle::Win32(raw) = window.window_handle().unwrap().as_raw() else {
            panic!("expected Win32");
        };
        let backends = match backend {
            "dx12" => wgpu::Backends::DX12,
            "vulkan" => wgpu::Backends::VULKAN,
            _ => panic!("expected dx12 or vulkan"),
        };
        let instance = wgpu::Instance::new(&wgpu::InstanceDescriptor {
            backends,
            flags: wgpu::InstanceFlags::empty(),
            ..Default::default()
        });
        let surface = instance.create_surface(window.clone()).unwrap();
        let adapter = instance
            .enumerate_adapters(backends)
            .into_iter()
            .find(|a| {
                matches!(
                    a.get_info().device_type,
                    wgpu::DeviceType::DiscreteGpu
                        | wgpu::DeviceType::IntegratedGpu
                        | wgpu::DeviceType::VirtualGpu
                ) && a.is_surface_supported(&surface)
            })
            .expect("no hardware adapter supporting desktop surface");
        println!("adapter={:?}", adapter.get_info());
        let (device, queue) =
            pollster::block_on(adapter.request_device(&Default::default())).unwrap();
        let size = window.inner_size();
        let mut config = surface
            .get_default_config(&adapter, size.width, size.height)
            .unwrap();
        let bgra = match config.format.remove_srgb_suffix() {
            wgpu::TextureFormat::Bgra8Unorm => true,
            wgpu::TextureFormat::Rgba8Unorm => false,
            other => panic!("unsupported surface format {other:?}"),
        };
        config.usage |= wgpu::TextureUsages::COPY_DST;
        config.present_mode = wgpu::PresentMode::Fifo;
        surface.configure(&device, &config);
        let label = device.create_buffer_init(&wgpu::util::BufferInitDescriptor {
            label: Some("Launcher hint"),
            contents: &label(hint, bgra),
            usage: wgpu::BufferUsages::COPY_SRC,
        });
        Self {
            hwnd: HWND(raw.hwnd.get() as _),
            window,
            surface,
            config,
            device,
            queue,
            label,
        }
    }

    pub fn draw(&mut self) -> bool {
        let size = self.window.inner_size();
        if size.width == 0 || size.height == 0 {
            return false;
        }
        if (size.width, size.height) != (self.config.width, self.config.height) {
            self.config.width = size.width;
            self.config.height = size.height;
            self.surface.configure(&self.device, &self.config);
        }
        let frame = match self.surface.get_current_texture() {
            Ok(frame) => frame,
            Err(wgpu::SurfaceError::Outdated | wgpu::SurfaceError::Lost) => {
                self.surface.configure(&self.device, &self.config);
                self.window.request_redraw();
                return false;
            }
            Err(wgpu::SurfaceError::Timeout) => {
                self.window.request_redraw();
                return false;
            }
            Err(e) => panic!("{e}"),
        };
        let view = frame.texture.create_view(&Default::default());
        let mut encoder = self.device.create_command_encoder(&Default::default());
        encoder.begin_render_pass(&wgpu::RenderPassDescriptor {
            color_attachments: &[Some(wgpu::RenderPassColorAttachment {
                view: &view,
                depth_slice: None,
                resolve_target: None,
                ops: wgpu::Operations {
                    load: wgpu::LoadOp::Clear(wgpu::Color {
                        r: 0.006,
                        g: 0.014,
                        b: 0.027,
                        a: 1.,
                    }),
                    store: wgpu::StoreOp::Store,
                },
            })],
            ..Default::default()
        });

        if size.width >= WIDTH && size.height >= HEIGHT {
            encoder.copy_buffer_to_texture(
                wgpu::TexelCopyBufferInfo {
                    buffer: &self.label,
                    layout: wgpu::TexelCopyBufferLayout {
                        bytes_per_row: Some(WIDTH * 4),
                        ..Default::default()
                    },
                },
                wgpu::TexelCopyTextureInfo {
                    origin: wgpu::Origin3d {
                        x: (size.width - WIDTH) / 2,
                        y: (size.height - HEIGHT) / 2,
                        z: 0,
                    },
                    ..frame.texture.as_image_copy()
                },
                wgpu::Extent3d {
                    width: WIDTH,
                    height: HEIGHT,
                    depth_or_array_layers: 1,
                },
            );
        }
        self.queue.submit([encoder.finish()]);
        self.window.pre_present_notify();
        frame.present();
        true
    }
}
