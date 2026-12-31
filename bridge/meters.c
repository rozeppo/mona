// meters.c - the shared level file (see meters.h).
#include "meters.h"
#include "config.h"
#include <fcntl.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

mona_meters *gMM;

uint64_t mm_now(void) { return clock_gettime_nsec_np(CLOCK_UPTIME_RAW); }

static void mm_path(char *out, size_t n) { cfg_path(out, n, "meters.bin"); }

mona_meters *mm_open_writer(void) {
    if (gMM) return gMM;
    char dir[1024]; cfg_dir(dir, sizeof dir); mkdir_p(dir);
    char p[1100]; mm_path(p, sizeof p);
    int fd = open(p, O_RDWR | O_CREAT, 0644);
    if (fd < 0) return NULL;
    if (ftruncate(fd, sizeof(mona_meters)) != 0) { close(fd); return NULL; }
    void *m = mmap(NULL, sizeof(mona_meters), PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
    close(fd);
    if (m == MAP_FAILED) return NULL;
    gMM = m;
    memset(gMM, 0, sizeof *gMM);                    // also faults every page in, off the audio thread
    gMM->magic = MM_MAGIC; gMM->version = MM_VERSION; gMM->size = sizeof *gMM;
    return gMM;
}

mona_meters *mm_open_ui(void) {
    static mona_meters *r;
    if (r) return r;
    char p[1100]; mm_path(p, sizeof p);
    int fd = open(p, O_RDWR);
    if (fd < 0) return NULL;
    struct stat st;
    if (fstat(fd, &st) != 0 || st.st_size < (off_t)sizeof(mona_meters)) { close(fd); return NULL; }
    void *m = mmap(NULL, sizeof(mona_meters), PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
    close(fd);
    if (m == MAP_FAILED) return NULL;
    mona_meters *mm = m;
    if (mm->magic != MM_MAGIC || mm->version != MM_VERSION) { munmap(m, sizeof(mona_meters)); return NULL; }
    r = mm;
    return r;
}
const mona_meters *mm_open_reader(void) { return mm_open_ui(); }
void mm_ui_alive(void) { mona_meters *mm = mm_open_ui(); if (mm) mm->ui_live = mm_now(); }

void mm_send_param(uint32_t id, uint32_t param, uint32_t scope, uint32_t element, float value) {
    mona_meters *mm = mm_open_ui();
    if (!mm) return;
    uint32_t w = atomic_load_explicit(&mm->cmd_w, memory_order_relaxed);
    mm->cmd[w % MM_CMDS] = (mm_cmd){id, param, scope, element, value, 0};
    atomic_store_explicit(&mm->cmd_w, w + 1, memory_order_release);
}
