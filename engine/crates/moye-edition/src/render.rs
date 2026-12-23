use base64::{display::Base64Display, engine::general_purpose::STANDARD};
use moye_export::ExportError;
use moye_import::PdfEdition;
use serde::{Deserialize, Serialize, Serializer};
use std::sync::{mpsc, Arc};
use std::thread;

#[cfg_attr(target_vendor = "apple", path = "render/quartz.rs")]
#[cfg_attr(not(target_vendor = "apple"), path = "render/pdfium.rs")]
mod backend;

pub(crate) use backend::{available, Renderer};

const INVALID: ExportError =
    ExportError::Invalid("无法核实墨叶原页的内容、权限或尺寸，未生成图版。");
const STOPPED: ExportError = ExportError::Invalid("墨叶原页渲染线程意外退出。");

#[derive(Clone, Copy, Deserialize)]
#[serde(try_from = "u8")]
pub enum RenderScale {
    Normal = 1,
    Double = 2,
}

impl TryFrom<u8> for RenderScale {
    type Error = &'static str;

    fn try_from(value: u8) -> Result<Self, Self::Error> {
        match value {
            1 => Ok(Self::Normal),
            2 => Ok(Self::Double),
            _ => Err("render_scale 须为 1 或 2"),
        }
    }
}

#[derive(Serialize)]
pub struct Bitmap {
    pub width: u32,
    pub height: u32,
    #[serde(rename = "png_base64", serialize_with = "encode")]
    pub png: Vec<u8>,
}

fn encode<S: Serializer>(bytes: &[u8], serializer: S) -> Result<S::Ok, S::Error> {
    serializer.collect_str(&Base64Display::new(bytes, &STANDARD))
}

/// A bridge session can move between host threads. The native document cannot:
/// create, use and release it on one thread, only after a real image request.
pub struct EditionSession {
    source: Arc<PdfEdition>,
    worker: Option<Worker>,
}

struct Worker {
    requests: mpsc::Sender<(usize, RenderScale)>,
    responses: mpsc::Receiver<Result<Bitmap, ExportError>>,
    thread: thread::JoinHandle<()>,
}

impl Worker {
    fn start(source: Arc<PdfEdition>) -> Result<Self, ExportError> {
        let (requests, pages) = mpsc::channel();
        let (images, responses) = mpsc::channel();
        let thread = thread::Builder::new()
            .name("moye-edition".into())
            .spawn(move || {
                let mut document = None;
                let mut draw = |index, scale| {
                    let doc = match &document {
                        Some(doc) => doc,
                        None => document.insert(Renderer::from_edition(&source)?),
                    };
                    bitmap(doc, index, scale)
                };
                for (index, scale) in pages {
                    if images.send(draw(index, scale)).is_err() {
                        break;
                    }
                }
            })
            .map_err(|_| ExportError::Invalid("无法启动墨叶原页渲染线程。"))?;
        Ok(Self {
            requests,
            responses,
            thread,
        })
    }
}

impl EditionSession {
    pub fn new(source: PdfEdition) -> Self {
        Self {
            source: Arc::new(source),
            worker: None,
        }
    }

    pub fn source(&self) -> &PdfEdition {
        &self.source
    }

    pub fn render(&mut self, index: usize, scale: RenderScale) -> Result<Bitmap, ExportError> {
        if index >= self.source.links().len() {
            return Err(INVALID);
        }
        let worker = match &self.worker {
            Some(worker) => worker,
            None => self.worker.insert(Worker::start(self.source.clone())?),
        };
        worker.requests.send((index, scale)).map_err(|_| STOPPED)?;
        worker.responses.recv().map_err(|_| STOPPED)?
    }
}

impl Drop for EditionSession {
    fn drop(&mut self) {
        if let Some(worker) = self.worker.take() {
            drop(worker.requests);
            // A worker panic already disconnects the reply and fails the request.
            let _ = worker.thread.join();
        }
    }
}

/// One-shot rendering. Use [`EditionSession`] for repeated page requests.
pub fn render(
    source: &PdfEdition,
    original_index: usize,
    scale: RenderScale,
) -> Result<Bitmap, ExportError> {
    if original_index >= source.links().len() {
        return Err(INVALID);
    }
    let document = Renderer::from_edition(source)?;
    bitmap(&document, original_index, scale)
}

pub(crate) fn same_cover(source: &PdfEdition, proof: &[u8]) -> Result<bool, ExportError> {
    let original = Renderer::from_edition(source)?;
    let expected = Renderer::new(proof, 1)?;
    let pixels = original.rgba(0, 1100, 1556)?;
    Ok(pixels.len() == 1100 * 1556 * 4 && pixels == expected.rgba(0, 1100, 1556)?)
}

pub(crate) fn bitmap(
    document: &Renderer,
    index: usize,
    scale: RenderScale,
) -> Result<Bitmap, ExportError> {
    let width = 550 * scale as u32;
    let height = 778 * scale as u32;
    let mut pixels = document.rgba(index, width, height)?;
    if pixels.len() != (width * height * 4) as usize {
        return Err(INVALID);
    }
    // Pure ink pages need one channel, not four. Even one coloured or
    // translucent pixel (punctuation, stamp, cover) keeps the full RGBA page.
    let gray = pixels
        .chunks_exact(4)
        .all(|p| p[0] == p[1] && p[1] == p[2] && p[3] == 255);
    let mut png = Vec::new();
    let mut encoder = png::Encoder::new(&mut png, width, height);
    if gray {
        for i in 0..pixels.len() / 4 {
            pixels[i] = pixels[i * 4];
        }
        pixels.truncate(pixels.len() / 4);
        encoder.set_color(png::ColorType::Grayscale);
        encoder.set_filter(png::Filter::NoFilter);
    } else {
        encoder.set_color(png::ColorType::Rgba);
        encoder.set_filter(png::Filter::Up);
    }
    encoder.set_source_srgb(png::SrgbRenderingIntent::Perceptual);
    encoder.set_deflate_compression(png::DeflateCompression::Level(3));
    let error = |_| ExportError::Invalid("墨叶原页 PNG 编码失败。");
    let mut writer = encoder.write_header().map_err(error)?;
    writer.write_image_data(&pixels).map_err(error)?;
    writer.finish().map_err(error)?;
    Ok(Bitmap { width, height, png })
}
