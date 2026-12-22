// SPDX-License-Identifier: LGPL-3.0-or-later
// Read one seekable BOOKMOBI from stdin, write a text-only EPUB workspace to stdout.
#include <stdio.h>
#include <string.h>
#ifdef _WIN32
#include <fcntl.h>
#include <io.h>
#endif
#include "mobi.h"
#define MINIZ_HEADER_FILE_ONLY
#include "miniz.c"

enum { BROKEN = 2, PROTECTED = 3, UNSUPPORTED = 4, TOO_LARGE = 5, OUTPUT_ERROR = 6 };
static const size_t MiB = 1024 * 1024;

static int check_header(const MOBIData *m) {
    if (!m->rh || !m->mh || !m->ph) return BROKEN;
    const MOBIMobiHeader *h = m->mh;
    if (m->rh->encryption_type || mobi_is_encrypted(m) ||
        (h->drm_offset && *h->drm_offset != MOBI_NOTSET && *h->drm_offset != 0) ||
        (h->drm_count && *h->drm_count != MOBI_NOTSET && *h->drm_count != 0)) return PROTECTED;
    if (!m->rh->text_record_count || m->rh->text_record_count >= m->ph->rec_count ||
        !m->rh->text_length || strcmp(h->mobi_magic, "MOBI")) return BROKEN;
    if (m->rh->text_length > 128 * MiB) return TOO_LARGE;
    size_t version = mobi_get_fileversion(m);
    if (version < 4 || version > 8 || !h->text_encoding ||
        (*h->text_encoding != MOBI_UTF8 && *h->text_encoding != MOBI_CP1252) ||
        mobi_is_dictionary(m) || mobi_is_replica(m)) return UNSUPPORTED;
    return 0;
}

static int write_parts(const MOBIRawml *book) {
    mz_zip_archive zip = {0};
    const char root[] = "<container><rootfiles><rootfile full-path=\"book.opf\"/></rootfiles></container>";
    if (!mz_zip_writer_init_heap(&zip, 0, 0) ||
        !mz_zip_writer_add_mem(&zip, "META-INF/container.xml", root, sizeof(root)-1, 0)) return OUTPUT_ERROR;
    bool opf = false;
    size_t total = 0;
    if (!book->markup) return UNSUPPORTED;
    for (int i = 0; i < 2; ++i) {
        for (const MOBIPart *p = i ? book->resources : book->markup; p; p = p->next) {
            char name[48];
            if (p->type == T_OPF) {
                strcpy(name, "book.opf");
                opf = true;
            } else if (p->type == T_NCX) {
                snprintf(name, sizeof(name), "resource%05zu.ncx", p->uid);
            } else if (!i && p->type == T_HTML) {
                snprintf(name, sizeof(name), "part%05zu.html", p->uid);
            } else if (!i || p->type == T_PDF) return UNSUPPORTED;
            else continue;
            if (p->size > 48 * MiB || (total += p->size) > 128 * MiB) return TOO_LARGE;
            if (!p->data || !p->size) return BROKEN;
            if (!mz_zip_writer_add_mem(&zip, name, p->data, p->size, 0)) return OUTPUT_ERROR;
        }
    }
    if (!opf) return BROKEN;
    void *out = NULL;
    size_t size = 0;
    if (!mz_zip_writer_finalize_heap_archive(&zip, &out, &size)) return OUTPUT_ERROR;
    return fwrite(out, 1, size, stdout) == size && !fflush(stdout) ? 0 : OUTPUT_ERROR;
}

int main(void) {
#ifdef _WIN32
    _setmode(_fileno(stdin), _O_BINARY);
    _setmode(_fileno(stdout), _O_BINARY);
#endif
    unsigned char header[78];
    if (fseek(stdin, 0, SEEK_END)) return BROKEN;
    long size = ftell(stdin);
    if (size < 78) return BROKEN;
    if (size > 256 * (long)MiB) return TOO_LARGE;
    rewind(stdin);
    if (fread(header, 1, sizeof(header), stdin) != sizeof(header)) return BROKEN;
    if (memcmp(header + 60, "BOOKMOBI", 8)) return UNSUPPORTED;
    unsigned count = header[76] * 256u + header[77];
    if (count < 2) return BROKEN;
    uint32_t first = 0, lower = 78 + count * 8;
    for (unsigned i = 0; i < count; ++i) {
        unsigned char rec[8];
        if (fread(rec, 1, sizeof(rec), stdin) != sizeof(rec)) return BROKEN;
        uint32_t offset = (uint32_t)rec[0] << 24 | rec[1] << 16 | rec[2] << 8 | rec[3];
        if (offset < lower || offset >= size) return BROKEN;
        if (!i) first = offset;
        lower = offset + 1;
    }
    if (fseek(stdin, first, SEEK_SET) || fread(header, 1, 40, stdin) != 40) return BROKEN;
    if (header[12] || header[13]) return PROTECTED;
    if (memcmp(header + 16, "MOBI", 4)) return UNSUPPORTED;
    rewind(stdin);
    MOBIData *m = mobi_init();
    if (!m) return TOO_LARGE;
    MOBI_RET status = mobi_load_file(m, stdin);
    if (status == MOBI_FILE_ENCRYPTED || status == MOBI_DRM_UNSUPPORTED) return PROTECTED;
    if (status == MOBI_FILE_UNSUPPORTED) return UNSUPPORTED;
    if (status != MOBI_SUCCESS) return BROKEN;
    // libmobi selects KF8 for a hybrid. Reject protection in either rendition.
    int error = check_header(m);
    if (error) return error;
    if (m->next) {
        error = check_header(m->next);
        if (error) return error;
        if (!mobi_is_kf8(m)) return BROKEN;
    }
    MOBIRawml *book = mobi_init_rawml(m);
    if (!book) return BROKEN;
    status = mobi_parse_rawml_opt(book, m, true, false, true);
    if (status == MOBI_FILE_ENCRYPTED || status == MOBI_DRM_UNSUPPORTED) return PROTECTED;
    if (status == MOBI_FILE_UNSUPPORTED) return UNSUPPORTED;
    if (status != MOBI_SUCCESS) return BROKEN;
    return write_parts(book);
}
