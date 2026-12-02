// macOS ships libarchive and its linker stub. Declare the subset of its public C ABI used here.
#include <sys/types.h>
#include <stddef.h>
#include <stdint.h>
#include <time.h>
struct archive;
struct archive_entry;
struct archive *archive_write_new(void);
int archive_write_set_format_7zip(struct archive *);
int archive_write_set_format_zip(struct archive *);
int archive_write_set_options(struct archive *, const char *);
int archive_write_set_bytes_per_block(struct archive *, int);
int archive_write_set_passphrase(struct archive *, const char *);
int archive_write_open_filename(struct archive *, const char *);
int archive_write_header(struct archive *, struct archive_entry *);
ssize_t archive_write_data(struct archive *, const void *, size_t);
int archive_write_finish_entry(struct archive *);
int archive_write_close(struct archive *);
int archive_write_free(struct archive *);
struct archive *archive_read_new(void);
int archive_read_support_format_7zip(struct archive *);
int archive_read_support_format_zip_seekable(struct archive *);
int archive_read_add_passphrase(struct archive *, const char *);
int archive_read_open_filename(struct archive *, const char *, size_t);
int archive_read_next_header(struct archive *, struct archive_entry **);
ssize_t archive_read_data(struct archive *, void *, size_t);
int archive_format(struct archive *);
int archive_read_free(struct archive *);
const char *archive_error_string(struct archive *);
struct archive_entry *archive_entry_new(void);
void archive_entry_free(struct archive_entry *);
void archive_entry_set_pathname_utf8(struct archive_entry *, const char *);
const char *archive_entry_pathname_utf8(struct archive_entry *);
void archive_entry_set_filetype(struct archive_entry *, unsigned int);
mode_t archive_entry_filetype(struct archive_entry *);
void archive_entry_set_perm(struct archive_entry *, mode_t);
mode_t archive_entry_perm(struct archive_entry *);
void archive_entry_set_size(struct archive_entry *, int64_t);
int64_t archive_entry_size(struct archive_entry *);
void archive_entry_set_mtime(struct archive_entry *, time_t, long);
time_t archive_entry_mtime(struct archive_entry *);
int archive_entry_mtime_is_set(struct archive_entry *);
int archive_entry_is_encrypted(struct archive_entry *);
const char *archive_entry_hardlink(struct archive_entry *);
