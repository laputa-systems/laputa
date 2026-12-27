#define _GNU_SOURCE
#include <inttypes.h>
#include <link.h>
#include <stdio.h>
#include <string.h>
#include <sys/auxv.h>

static int writable = 41;
static int *const volatile relro_pointer
    __attribute__((section(".data.rel.ro"))) = &writable;
static int relro_found;
static int relro_read_only;

static int check_relro(struct dl_phdr_info *image, size_t size, void *data)
{
    for (size_t i = 0; i < image->dlpi_phnum; i++) {
        const ElfW(Phdr) *phdr = &image->dlpi_phdr[i];
        if (phdr->p_type != PT_GNU_RELRO)
            continue;

        relro_found = 1;
        uintptr_t start = image->dlpi_addr + phdr->p_vaddr;
        uintptr_t end = start + phdr->p_memsz;
        uintptr_t pointer = (uintptr_t)&relro_pointer;
        if (pointer < start || pointer >= end)
            return 1;

        uintptr_t page_mask = -(uintptr_t)getauxval(AT_PAGESZ);
        start &= page_mask;
        end &= page_mask;
        if (start >= end || pointer >= end)
            return 1;

        FILE *maps = fopen("/proc/self/maps", "r");
        if (!maps)
            return 1;

        uintptr_t cursor = start;
        char line[512];
        while (cursor < end && fgets(line, sizeof line, maps)) {
            uintptr_t low, high;
            char permissions[5];
            if (sscanf(line, "%" SCNxPTR "-%" SCNxPTR " %4s", &low, &high,
                       permissions) != 3 || cursor < low || cursor >= high)
                continue;
            if (strcmp(permissions, "r--p"))
                break;
            cursor = high;
        }
        fclose(maps);
        relro_read_only = cursor >= end;
        return 1;
    }
    return 1;
}

__attribute__((constructor))
static void inspect_startup(void)
{
    dl_iterate_phdr(check_relro, NULL);
}

int main(int argc, char **argv)
{
    int expect_relro = argc == 1;
    if (relro_found != expect_relro || (expect_relro && !relro_read_only)) {
        fputs("unexpected PT_GNU_RELRO protection at constructor entry\n", stderr);
        return 1;
    }

    int *pointer = relro_pointer;
    if (pointer != &writable || ++*pointer != 42) {
        fputs("static PIE relocation or writable data failed\n", stderr);
        return 1;
    }
    puts(expect_relro ? "static PIE RELRO is read-only" : "static PIE without RELRO runs");
}
