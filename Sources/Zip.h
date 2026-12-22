#include <stdint.h>
#include <stddef.h>
#include <zlib.h>
// macOS ships libarchive but not its public headers in the macOS SDK.
struct archive;
struct archive_entry;
struct archive *archive_read_new(void);
int archive_read_support_format_zip(struct archive *);
int archive_read_open_filename(struct archive *, const char *, size_t);
int archive_read_next_header(struct archive *, struct archive_entry **);
const char *archive_entry_pathname_utf8(struct archive_entry *);
int archive_entry_is_encrypted(struct archive_entry *);
int64_t archive_read_data(struct archive *, void *, size_t);
int archive_read_free(struct archive *);
