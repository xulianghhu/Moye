use super::{
    internal, present, unknown_session, validate_book, with_opened, Error, Named, Opened,
    ResultData, SESSIONS,
};
use moye_export::{Binding, BookOptions, ExportControl, ExportResult};
use serde::{Deserialize, Serialize};
use std::path::PathBuf;
use std::sync::Arc;
use std::thread::{self, JoinHandle};

#[derive(Deserialize)]
#[serde(rename_all = "snake_case")]
enum Format {
    Pdf,
    Epub,
    Html,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct Request {
    session: u64,
    format: Format,
    path: PathBuf,
    fonts_dir: PathBuf,
    #[serde(default, deserialize_with = "present")]
    book: Option<Named<BookOptions>>,
    #[serde(default, deserialize_with = "present")]
    binding: Option<Named<Binding>>,
}

#[derive(Serialize)]
pub(super) struct Output {
    path: PathBuf,
    #[serde(skip_serializing_if = "Option::is_none")]
    booklets: Option<usize>,
    #[serde(flatten)]
    result: ExportResult,
}

impl Request {
    fn write(self, opened: &mut Opened, control: &ExportControl) -> Result<Output, Error> {
        let book = self.book.as_ref().map(|Named(options)| options);
        if let Some(options) = book {
            validate_book(options)?;
        }
        if let Some(Named(binding)) = self.binding {
            let (Format::Pdf, Some(options)) = (self.format, book) else {
                return Err(Error {
                    code: "invalid_request",
                    message: "线装分册仅用于 PDF，请提供成书选项 book。".into(),
                });
            };
            let Opened::Manuscript(state) = opened else {
                return Err(Error {
                    code: "read_only_edition",
                    message: "保版成书不能重新拼版，请使用原始文稿。".into(),
                });
            };
            let (result, booklets) = moye_export::export_thread_bound(
                &mut state.layout,
                &self.path,
                &self.fonts_dir,
                options,
                binding,
                control,
            )?;
            return Ok(Output {
                path: self.path,
                booklets: Some(booklets),
                result,
            });
        }
        let result = match opened {
            Opened::Manuscript(state) => {
                let write = match self.format {
                    Format::Pdf => moye_export::export_pdf_with_control,
                    Format::Epub => moye_export::export_epub_with_control,
                    Format::Html => moye_export::export_html_with_control,
                };
                write(
                    &mut state.layout,
                    &self.path,
                    &self.fonts_dir,
                    book,
                    control,
                )?
            }
            Opened::Edition(edition) => {
                let options = book.ok_or_else(|| Error {
                    code: "invalid_request",
                    message: "保版导出须明确提供封面选项 book。".into(),
                })?;
                let write = match self.format {
                    Format::Pdf => moye_edition::export_pdf_with_control,
                    Format::Epub => moye_edition::export_epub_with_control,
                    Format::Html => moye_edition::export_html_with_control,
                };
                write(
                    edition.source(),
                    &self.path,
                    &self.fonts_dir,
                    options,
                    control,
                )?
            }
        };
        Ok(Output {
            path: self.path,
            booklets: None,
            result,
        })
    }

    pub(super) fn run(self) -> Result<ResultData, Error> {
        with_opened(self.session, |opened| {
            self.write(opened, &ExportControl::default())
                .map(ResultData::Export)
        })
    }

    pub(super) fn start(self) -> Result<ResultData, Error> {
        let mut sessions = SESSIONS.lock().map_err(|_| internal())?;
        let id = sessions.last_job.checked_add(1).ok_or_else(internal)?;
        let entry = sessions
            .active
            .get_mut(&self.session)
            .ok_or_else(unknown_session)?;
        // All handle clones originate under this lock. Do not queue a worker
        // behind an already admitted synchronous operation on this session.
        if entry.job.is_some() || Arc::strong_count(&entry.opened) != 1 {
            return Err(busy());
        }
        let opened = entry.opened.clone();
        let control = Arc::new(ExportControl::default());
        let writer = control.clone();
        let thread = thread::Builder::new()
            .name("moye-export".into())
            .spawn(move || {
                let mut state = opened.lock().map_err(|_| internal())?;
                self.write(&mut state, &writer)
            })
            .map_err(|e| Error {
                code: "export_failed",
                message: format!("无法启动写出线程：{e}"),
            })?;
        entry.job = Some(Job {
            id,
            control,
            thread,
        });
        sessions.last_job = id;
        Ok(ResultData::ExportStarted { job: id })
    }
}

pub(super) fn busy() -> Error {
    Error {
        code: "export_busy",
        message: "当前会话仍在处理请求或有待收取的导出结果".into(),
    }
}

pub(super) struct Job {
    id: u64,
    control: Arc<ExportControl>,
    thread: JoinHandle<Result<Output, Error>>,
}

impl Job {
    /// Closing abandons the result, but not the worker or its temporary file.
    pub(super) fn close(self) -> Result<(), Error> {
        self.control.cancel();
        self.thread.join().map(drop).map_err(|_| internal())
    }
}

pub(super) fn poll(session: u64, job: u64, cancel: bool) -> Result<ResultData, Error> {
    let mut sessions = SESSIONS.lock().map_err(|_| internal())?;
    let entry = sessions
        .active
        .get_mut(&session)
        .ok_or_else(unknown_session)?;
    let active = entry
        .job
        .as_ref()
        .filter(|j| j.id == job)
        .ok_or_else(|| Error {
            code: "unknown_export",
            message: "本次导出不存在或结果已收取".into(),
        })?;
    if cancel {
        return Ok(ResultData::ExportStop {
            accepted: !active.thread.is_finished() && active.control.cancel(),
        });
    }
    if !active.thread.is_finished() {
        return Ok(ResultData::ExportRunning {
            job,
            done: false,
            progress: active.control.progress(),
        });
    }
    let finished = entry.job.take().unwrap();
    drop(sessions);
    let output = finished.thread.join().map_err(|_| internal())??;
    Ok(ResultData::ExportDone {
        job,
        done: true,
        output,
    })
}
