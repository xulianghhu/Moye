use super::{ExportError, INVALID};
use moye_import::PdfEdition;
use pdfium_render::prelude::*;
use std::sync::LazyLock;

// Never look for native code beside an imported book or in the working directory.
static PDFIUM: LazyLock<Result<Pdfium, &'static str>> = LazyLock::new(|| {
    #[cfg(target_os = "android")]
    let path = "libmoye_pdfium.so";
    #[cfg(not(target_os = "android"))]
    let path = {
        let exe = std::env::current_exe().map_err(|_| "无法定位 PDFium 宿主程序。")?;
        let dir = exe
            .parent()
            .filter(|dir| dir.is_absolute())
            .ok_or("无法定位 PDFium 安装目录。")?;
        Pdfium::pdfium_platform_library_name_at_path(dir)
    };
    Pdfium::bind_to_library(path)
        .map(Pdfium::new)
        .map_err(|_| "缺少兼容的随附 PDFium，无法预览原页或导出图版 EPUB、HTML，仍可另存保版 PDF。")
});

pub(crate) fn available() -> bool {
    PDFIUM.is_ok()
}

pub(crate) struct Renderer<'a>(PdfDocument<'a>);

impl<'a> Renderer<'a> {
    pub(crate) fn from_edition(source: &'a PdfEdition) -> Result<Self, ExportError> {
        Self::new(source.original(), source.links().len())
    }

    pub(crate) fn new(bytes: &'a [u8], count: usize) -> Result<Self, ExportError> {
        let pdfium = PDFIUM
            .as_ref()
            .map_err(|message| ExportError::Invalid(message))?;
        let doc = pdfium
            .load_pdf_from_byte_slice(bytes, None)
            .map_err(|_| INVALID)?;
        if !matches!(
            doc.permissions().security_handler_revision(),
            Ok(PdfSecurityHandlerRevision::Unprotected)
        ) || doc.pages().len() as usize != count
        {
            return Err(INVALID);
        }
        Ok(Self(doc))
    }

    pub(crate) fn rgba(
        &self,
        index: usize,
        width: u32,
        height: u32,
    ) -> Result<Vec<u8>, ExportError> {
        let page = self
            .0
            .pages()
            .get(index.try_into().map_err(|_| INVALID)?)
            .map_err(|_| INVALID)?;
        if page.width().value != 550.
            || page.height().value != 778.
            || !matches!(page.rotation(), Ok(PdfPageRenderRotation::None))
        {
            return Err(INVALID);
        }
        let config = PdfRenderConfig::new()
            .set_target_size(width as i32, height as i32)
            .render_form_data(false)
            .render_annotations(false);
        let result = page.render_with_config(&config).map_err(|_| INVALID)?;
        Ok(result.as_rgba_bytes())
    }
}
