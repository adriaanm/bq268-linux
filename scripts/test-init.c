/*
 * Minimal static init for boot testing.
 * Mounts filesystems, runs memtest, then sleeps.
 * Build: arm-linux-gnueabihf-gcc -static -o test-init scripts/test-init.c
 */
#include <unistd.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
#include <sys/mount.h>
#include <sys/mman.h>
#include <sys/reboot.h>
#include <sys/stat.h>

static void msg(const char *s)
{
	int fd = open("/dev/console", O_WRONLY);
	if (fd >= 0) {
		write(fd, s, strlen(s));
		close(fd);
	}
}

static int memtest(int max_pages)
{
	int page_size = 4096;
	void **pages = calloc(max_pages, sizeof(void *));
	char buf[128];
	int allocated = 0;
	int errors = 0;

	if (!pages) {
		msg("memtest: calloc failed\n");
		return 1;
	}

	snprintf(buf, sizeof(buf),
		 "memtest: allocating up to %d pages (%d KB)\n",
		 max_pages, max_pages * page_size / 1024);
	msg(buf);

	/* Phase 1: allocate + write */
	msg("phase 1: allocate + write\n");
	for (int i = 0; i < max_pages; i++) {
		pages[i] = mmap(NULL, page_size,
				PROT_READ | PROT_WRITE,
				MAP_PRIVATE | MAP_ANONYMOUS | MAP_POPULATE,
				-1, 0);
		if (pages[i] == MAP_FAILED) {
			snprintf(buf, sizeof(buf),
				 "  mmap failed at page %d\n", i);
			msg(buf);
			break;
		}

		volatile uint32_t *p = pages[i];
		uint32_t pattern = 0xDEAD0000 | i;
		for (int j = 0; j < page_size / 4; j++)
			p[j] = pattern;

		allocated++;

		if (allocated % 32 == 0) {
			snprintf(buf, sizeof(buf),
				 "  alloc+write: %d pages (%d KB)\n",
				 allocated, allocated * page_size / 1024);
			msg(buf);
		}
	}

	snprintf(buf, sizeof(buf), "  allocated %d pages\n", allocated);
	msg(buf);

	/* Phase 2: verify */
	msg("phase 2: verify\n");
	for (int i = 0; i < allocated; i++) {
		volatile uint32_t *p = pages[i];
		uint32_t pattern = 0xDEAD0000 | i;
		for (int j = 0; j < page_size / 4; j++) {
			if (p[j] != pattern)
				errors++;
		}
		if ((i + 1) % 256 == 0) {
			snprintf(buf, sizeof(buf),
				 "  verified: %d pages, %d errors\n",
				 i + 1, errors);
			msg(buf);
		}
	}

	snprintf(buf, sizeof(buf),
		 "DONE: %d pages tested, %d errors\n", allocated, errors);
	msg(buf);

	for (int i = 0; i < allocated; i++)
		munmap(pages[i], page_size);
	free(pages);

	return errors;
}

int main(void)
{
	mkdir("/dev", 0755);
	mkdir("/sys", 0755);
	mkdir("/proc", 0755);

	mount("devtmpfs", "/dev", "devtmpfs", 0, NULL);
	mount("sysfs", "/sys", "sysfs", 0, NULL);
	mount("proc", "/proc", "proc", 0, NULL);

	msg("\n*** MEMTEST BOOT ***\n\n");

	memtest(4096);

	msg("\nSleeping 120s then reboot...\n");
	sync();
	sleep(120);
	reboot(0x01234567);
	return 0;
}
