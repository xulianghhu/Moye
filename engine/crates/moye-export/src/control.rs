use crate::{BookPart, ExportError, Result};
use serde::Serialize;
use std::sync::{Mutex, MutexGuard};

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum ExportStage {
    #[default]
    Preparing,
    Cover,
    Contents,
    Body,
    Fonts,
    Copy,
    Rebind,
    Verify,
    Finishing,
    Publishing,
}

impl From<BookPart> for ExportStage {
    fn from(part: BookPart) -> Self {
        match part {
            BookPart::Cover => Self::Cover,
            BookPart::Contents => Self::Contents,
            BookPart::Body => Self::Body,
        }
    }
}

#[derive(Clone, Copy, Debug, Default, Serialize)]
pub struct ExportProgress {
    pub stage: ExportStage,
    /// Physical pages emitted, including any cover and contents. Not a receipt.
    pub pages: usize,
    pub total_pages: Option<usize>,
    pub stopping: bool,
}

/// One per attempt. Share with the controller, never with another writer.
/// No I/O, layout or caller code runs while the snapshot is locked.
#[derive(Default)]
pub struct ExportControl(Mutex<ExportProgress>);

impl ExportControl {
    pub fn progress(&self) -> ExportProgress {
        *self.0.lock().unwrap()
    }

    /// The final transition to Publishing and cancellation take the same lock.
    /// After that transition only the no-clobber operation decides the outcome.
    pub fn cancel(&self) -> bool {
        let mut progress = self.0.lock().unwrap();
        if progress.stage == ExportStage::Publishing {
            return false;
        }
        progress.stopping = true;
        true
    }

    fn running(&self) -> Result<MutexGuard<'_, ExportProgress>> {
        let progress = self.0.lock().unwrap();
        if progress.stopping {
            return Err(ExportError::Cancelled);
        }
        Ok(progress)
    }

    pub fn check(&self) -> Result<()> {
        self.running().map(drop)
    }

    pub fn stage(&self, stage: ExportStage) -> Result<()> {
        self.running()?.stage = stage;
        Ok(())
    }

    pub fn written(&self, pages: usize, total_pages: Option<usize>) -> Result<()> {
        let mut progress = self.running()?;
        progress.pages = pages;
        progress.total_pages = total_pages;
        Ok(())
    }
}
