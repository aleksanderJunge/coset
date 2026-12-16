/* GPL-2.0-or-later. Included in the worker's writet1.c.
 * Only the encrypted Subrs and CharStrings tail is reused. The font
 * descriptor, encoding, metrics, subset name and Unicode maps are computed
 * by pdfTeX on every pass. A new glyph or a changed header is a miss.
 * The parent never reads these bytes. Each of the two banks has a single writer.
 */
#include <sys/mman.h>
#include <fcntl.h>
#include <sys/stat.h>

enum { COSET_SLOTS = 48, COSET_HEADER = 16384, COSET_TAIL = 65536 };
struct coset_key {
    dev_t device;
    ino_t inode;
    off_t size;
    struct timespec changed;
    int all, fixed, length;
    unsigned char bytes[COSET_HEADER];
};
struct coset_slot {
    struct coset_key key;
    int length2, length3;
    volatile unsigned used;
    unsigned char bytes[COSET_TAIL];
};
static struct {
    unsigned cursor;
    struct coset_slot slots[COSET_SLOTS];
} *coset_fonts;

void coset_fonts_init(void)
{
    void *p = mmap(NULL, 2 * sizeof(*coset_fonts), PROT_READ | PROT_WRITE,
                   MAP_ANON | MAP_SHARED, -1, 0);
    if (p != MAP_FAILED) coset_fonts = p;
}

/* Whole-document and visible-page children can run concurrently. */
void coset_full_fonts(void)
{
    if (coset_fonts) ++coset_fonts;
}

static int coset_font_key(struct coset_key *key)
{
    struct avl_traverser t;
    struct stat s;
    char *glyph;
    int len = fb_offset();
    char location[PATH_MAX];
    if (!coset_fonts || fcntl(fileno(t1_file), F_GETPATH, location) < 0
        || strncmp(location, "/usr/local/texlive/", sizeof("/usr/local/texlive/")-1)
        || t1_pfa || len <= 0 || len > COSET_HEADER || fstat(fileno(t1_file), &s)
        || !S_ISREG(s.st_mode)) return 0;
    memset(key, 0, sizeof(*key));
    key->device = s.st_dev;
    key->inode = s.st_ino;
    key->changed = s.st_ctimespec;
    key->size = s.st_size;
    key->fixed = fixedcontent;
    key->all = fd_cur->all_glyphs;
    key->length = len;
    memcpy(key->bytes, fb_array, len);
    avl_t_init(&t, fd_cur->gl_tree);
    for (glyph = avl_t_first(&t, fd_cur->gl_tree); glyph; glyph = avl_t_next(&t)) {
        size_t n = strlen(glyph) + 1;
        if (n > (size_t)(COSET_HEADER - key->length)) return 0;
        memcpy(key->bytes + key->length, glyph, n);
        key->length += (int)n;
    }
    return 1;
}

extern void coset_append(const unsigned char *, unsigned);

static int coset_cached_tail(const struct coset_key *key)
{
    for (unsigned i = 0; i < COSET_SLOTS; ++i) {
        const struct coset_slot *slot = &coset_fonts->slots[i];
        unsigned n = slot->used;
        if (!n || n > COSET_TAIL || memcmp(&slot->key, key, sizeof(*key))) continue;
        coset_append(slot->bytes, n);
        t1_length2 = slot->length2;
        t1_length3 = slot->length3;
        t1_eexec_encrypt = false;
        t1_cs = false;
        t1_in_eexec = 2;
        return 1;
    }
    return 0;
}

static void coset_save_tail(const struct coset_key *key, int start)
{
    int n = fb_offset() - start;
    if (n <= 0 || n > COSET_TAIL || t1_synthetic) return;
    struct coset_slot *slot = &coset_fonts->slots[coset_fonts->cursor++ % COSET_SLOTS];
    slot->used = 0;
    slot->key = *key;
    slot->length2 = t1_length2;
    slot->length3 = t1_length3;
    memcpy(slot->bytes, fb_array + start, n);
    slot->used = (unsigned)n;
}

static void coset_subset(void)
{
    struct coset_key key;
    int start = fb_offset();
    size_t count = avl_count(fd_cur->gl_tree);
    int eligible = coset_font_key(&key);
    if (eligible && coset_cached_tail(&key)) return;
    t1_read_subrs();
    t1_subset_charstrings();
    t1_subset_end();
    /* A seac accent can cause extra glyphs to be marked during subsetting. */
    if (eligible && count == avl_count(fd_cur->gl_tree)) coset_save_tail(&key, start);
}
