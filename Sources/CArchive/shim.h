#pragma once
// macOS ships libarchive and its SDK link stub, but omits the public headers.
// Only the stable reader ABI used by the ZIP importer is declared here.
#include <stdint.h>
#include <sys/types.h>

struct archive;
struct archive_entry;

struct archive *archive_read_new(void);
int archive_read_support_format_zip(struct archive *);
int archive_read_set_format_option(struct archive *, const char *, const char *, const char *);
int archive_read_open_fd(struct archive *, int, size_t);
int archive_read_next_header(struct archive *, struct archive_entry **);
ssize_t archive_read_data(struct archive *, void *, size_t);
int archive_read_free(struct archive *);
const char *archive_entry_pathname(struct archive_entry *);
const char *archive_entry_symlink(struct archive_entry *);
const char *archive_entry_hardlink(struct archive_entry *);
int archive_entry_size_is_set(struct archive_entry *);
int64_t archive_entry_size(struct archive_entry *);
mode_t archive_entry_mode(struct archive_entry *);
enum { TACKROOM_ARCHIVE_OK = 0, TACKROOM_ARCHIVE_EOF = 1 };
