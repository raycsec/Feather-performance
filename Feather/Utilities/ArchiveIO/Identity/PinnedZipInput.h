/* Private read-only MiniZip adapter. dup+fdopen would share a seek pointer
   between lanes. Independent buffered pread cursors pin every byte to the
   selected inode without fetching the archive path again. */
struct FARFDInput {
    int fd, error;
    uint64_t pos, size, cacheStart;
    size_t cacheBytes;
    unsigned char cache[16384];
};
static voidpf ZCALLBACK far_fd_open(voidpf opaque, const void *file, int mode) {
    (void)opaque;
    if (!file || (mode & ZLIB_FILEFUNC_MODE_WRITE)) return NULL;
    int fd = (int)((uintptr_t)file - 1);
    struct stat st;
    if (fstat(fd, &st) || !S_ISREG(st.st_mode) || st.st_size < 0) return NULL;
    struct FARFDInput *s = calloc(1, sizeof(*s));
    if (s) { s->fd = fd; s->size = (uint64_t)st.st_size; }
    return s;
}
static ssize_t far_pread(int fd, void *buf, size_t n, off_t pos) {
    ssize_t result;
    do { result = pread(fd, buf, n, pos); } while (result < 0 && errno == EINTR);
    return result;
}
static uLong ZCALLBACK far_fd_read(voidpf opaque, voidpf stream, void *out, uLong bytes) {
    (void)opaque;
    struct FARFDInput *s = stream;
    if (!s || s->pos > s->size) return 0;
    uint64_t target = bytes;
    if (target > s->size - s->pos) target = s->size - s->pos;
    size_t used = 0;
    while ((uint64_t)used < target) {
        uint64_t wanted = target - used;
        if (s->pos >= s->cacheStart && s->pos - s->cacheStart < s->cacheBytes) {
            size_t offset = (size_t)(s->pos - s->cacheStart);
            size_t n = s->cacheBytes - offset;
            if (n > wanted) n = (size_t)wanted;
            memcpy((unsigned char *)out + used, s->cache + offset, n);
            used += n; s->pos += n;
        } else if (wanted >= sizeof(s->cache)) {
            size_t n = wanted > INT_MAX ? INT_MAX : (size_t)wanted;
            ssize_t got = far_pread(s->fd, (unsigned char *)out + used, n, (off_t)s->pos);
            if (got <= 0) { s->error = 1; break; }
            used += (size_t)got; s->pos += (uint64_t)got;
        } else {
            ssize_t got = far_pread(s->fd, s->cache, sizeof(s->cache), (off_t)s->pos);
            if (got <= 0) { s->error = 1; break; }
            s->cacheStart = s->pos; s->cacheBytes = (size_t)got;
        }
    }
    return (uLong)used;
}
static ZPOS64_T ZCALLBACK far_fd_tell(voidpf opa, voidpf stream) {
    (void)opa; return ((struct FARFDInput *)stream)->pos;
}
static long ZCALLBACK far_fd_seek(voidpf opa, voidpf stream, ZPOS64_T raw, int origin) {
    (void)opa;
    struct FARFDInput *s = stream;
    uint64_t base, off = raw;
    switch (origin) {
        case ZLIB_FILEFUNC_SEEK_SET: base = 0; break;
        case ZLIB_FILEFUNC_SEEK_CUR: base = s->pos; break;
        case ZLIB_FILEFUNC_SEEK_END: base = s->size; break;
        default: return -1;
    }
    if (origin != ZLIB_FILEFUNC_SEEK_SET && off > INT64_MAX) {
        uint64_t back = ~off + 1;
        if (back > base) return -1;
        s->pos = base - back;
    } else {
        if (off > s->size - base) return -1;
        s->pos = base + off;
    }
    return 0;
}
static int ZCALLBACK far_fd_close(voidpf opa, voidpf stream) { (void)opa; free(stream); return 0; }
static int ZCALLBACK far_fd_error(voidpf opa, voidpf stream) { (void)opa; return ((struct FARFDInput *)stream)->error; }
static uLong ZCALLBACK far_fd_write(voidpf opa, voidpf stream, const void *buf, uLong n) {
    (void)opa; (void)buf; (void)n; ((struct FARFDInput *)stream)->error = 1; return 0;
}
