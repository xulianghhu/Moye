use super::{ExportError, INVALID};
use moye_import::PdfEdition;
use objc2_core_foundation::{CFData, CFRetained};
use objc2_core_graphics::{
    kCGColorSpaceSRGB, CGBitmapContextCreate, CGColorSpace, CGContext, CGDataProvider,
    CGImageAlphaInfo, CGPDFBox, CGPDFDocument, CGPDFPage,
};
use std::{ffi::c_void, ptr::NonNull, sync::Arc};

pub(crate) fn available() -> bool {
    true
}

pub(crate) struct Renderer(CFRetained<CGPDFDocument>);

unsafe extern "C-unwind" fn release_snapshot(info: *mut c_void, _: NonNull<c_void>, _: usize) {
    // SAFETY: the provider releases its one Arc::into_raw reference exactly once.
    unsafe { drop(Arc::from_raw(info.cast::<Vec<u8>>())) }
}

impl Renderer {
    pub(crate) fn from_edition(source: &PdfEdition) -> Result<Self, ExportError> {
        let bytes = source.original();
        let owner = Arc::into_raw(source.snapshot());
        // SAFETY: the provider retains an independent owner of this immutable
        // allocation until Quartz is done, including any retained PDF pages.
        let provider = unsafe {
            CGDataProvider::with_data(
                owner.cast_mut().cast(),
                bytes.as_ptr().cast(),
                bytes.len(),
                Some(release_snapshot),
            )
        };
        let Some(provider) = provider else {
            // SAFETY: no provider was created to take ownership of this reference.
            unsafe { drop(Arc::from_raw(owner)) };
            return Err(INVALID);
        };
        Self::open(&provider, source.links().len())
    }

    pub(crate) fn new(bytes: &[u8], count: usize) -> Result<Self, ExportError> {
        let data = CFData::from_bytes(bytes);
        let provider = CGDataProvider::with_cf_data(Some(&data)).ok_or(INVALID)?;
        Self::open(&provider, count)
    }

    fn open(provider: &CGDataProvider, count: usize) -> Result<Self, ExportError> {
        let doc = CGPDFDocument::with_provider(Some(provider)).ok_or(INVALID)?;
        if CGPDFDocument::is_encrypted(Some(&doc))
            || !CGPDFDocument::allows_copying(Some(&doc))
            || !CGPDFDocument::allows_printing(Some(&doc))
            || CGPDFDocument::number_of_pages(Some(&doc)) != count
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
        let page = CGPDFDocument::page(Some(&self.0), index + 1).ok_or(INVALID)?;
        let media = CGPDFPage::box_rect(Some(&page), CGPDFBox::MediaBox);
        if media.origin.x != 0.
            || media.origin.y != 0.
            || media.size.width != 550.
            || media.size.height != 778.
            || CGPDFPage::rotation_angle(Some(&page)) != 0
        {
            return Err(INVALID);
        }
        // SAFETY: Core Graphics exports this immutable sRGB name for the process lifetime.
        let space = CGColorSpace::with_name(Some(unsafe { kCGColorSpaceSRGB })).ok_or(INVALID)?;
        let mut pixels = vec![255; (width * height * 4) as usize];
        // SAFETY: the context has exclusive use of this fixed RGBA allocation
        // until it is dropped below. Drawing is synchronous and no image escapes.
        let context = unsafe {
            CGBitmapContextCreate(
                pixels.as_mut_ptr().cast(),
                width as usize,
                height as usize,
                8,
                width as usize * 4,
                Some(&space),
                CGImageAlphaInfo::PremultipliedLast.0,
            )
        }
        .ok_or(INVALID)?;
        CGContext::scale_ctm(
            Some(&context),
            f64::from(width) / 550.,
            f64::from(height) / 778.,
        );
        CGContext::draw_pdf_page(Some(&context), Some(&page));
        drop(context);
        Ok(pixels)
    }
}
