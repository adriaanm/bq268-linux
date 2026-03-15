/*
 * memtest-user.c — Incremental page allocator + pattern tester
 *
 * Allocates pages one at a time, writes a pattern, verifies it,
 * and prints progress. When the system crashes, the last printed
 * page number indicates the threshold.
 *
 * Build: arm-linux-gnueabihf-gcc -static -O2 -o memtest-user memtest-user.c
 * Usage: ./memtest-user [max_pages] [page_size]
 *        defaults: max_pages=8192 (32 MB), page_size=4096
 */

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
#include <sys/mman.h>
#include <unistd.h>
#include <time.h>

#define DEFAULT_MAX_PAGES 8192
#define DEFAULT_PAGE_SIZE 4096

static int verify_pattern(volatile uint32_t *page, int page_size,
			  uint32_t pattern, int page_num)
{
	int words = page_size / sizeof(uint32_t);
	int errors = 0;

	for (int i = 0; i < words; i++) {
		uint32_t got = page[i];
		if (got != pattern) {
			if (errors < 5)
				fprintf(stderr,
					"  CORRUPTION page %d offset %d: "
					"wrote 0x%08x read 0x%08x "
					"(xor 0x%08x)\n",
					page_num, i * 4, pattern, got,
					pattern ^ got);
			errors++;
		}
	}
	return errors;
}

static void fill_pattern(volatile uint32_t *page, int page_size,
			 uint32_t pattern)
{
	int words = page_size / sizeof(uint32_t);
	for (int i = 0; i < words; i++)
		page[i] = pattern;
}

int main(int argc, char **argv)
{
	int max_pages = argc > 1 ? atoi(argv[1]) : DEFAULT_MAX_PAGES;
	int page_size = argc > 2 ? atoi(argv[2]) : DEFAULT_PAGE_SIZE;
	int total_errors = 0;

	/* Disable buffering so output appears on fbcon immediately */
	setvbuf(stdout, NULL, _IONBF, 0);
	setvbuf(stderr, NULL, _IONBF, 0);

	printf("memtest: allocating up to %d pages (%d MB), page_size=%d\n",
	       max_pages, (max_pages * page_size) / (1024 * 1024), page_size);

	void **pages = calloc(max_pages, sizeof(void *));
	if (!pages) {
		perror("calloc page array");
		return 1;
	}

	/* Phase 1: Allocate and write pattern */
	printf("phase 1: allocate + write\n");
	int allocated = 0;
	for (int i = 0; i < max_pages; i++) {
		pages[i] = mmap(NULL, page_size, PROT_READ | PROT_WRITE,
				MAP_PRIVATE | MAP_ANONYMOUS | MAP_POPULATE,
				-1, 0);
		if (pages[i] == MAP_FAILED) {
			printf("  mmap failed at page %d: ", i);
			perror("");
			break;
		}

		/* Pattern: page number + offset to detect misrouting */
		uint32_t pattern = 0xdead0000 | (i & 0xffff);
		fill_pattern(pages[i], page_size, pattern);
		allocated++;

		/* Optional: yield between pages to reduce bus pressure */
		if ((i + 1) % 64 == 0)
			usleep(1000); /* 1ms pause every 64 pages */

		if ((i + 1) % 32 == 0)
			printf("  alloc+write: %d pages (%d KB)\n",
			       i + 1, ((i + 1) * page_size) / 1024);
	}
	printf("  allocated %d pages (%d MB)\n",
	       allocated, (allocated * page_size) / (1024 * 1024));

	/* Phase 2: Verify all patterns */
	printf("phase 2: verify\n");
	for (int i = 0; i < allocated; i++) {
		uint32_t pattern = 0xdead0000 | (i & 0xffff);
		int errs = verify_pattern(pages[i], page_size, pattern, i);
		total_errors += errs;

		if ((i + 1) % 256 == 0)
			printf("  verified: %d pages, %d errors so far\n",
			       i + 1, total_errors);
	}

	/* Phase 3: Inverse pattern to test all bits */
	printf("phase 3: inverse pattern + verify\n");
	for (int i = 0; i < allocated; i++) {
		uint32_t pattern = ~(0xdead0000 | (i & 0xffff));
		fill_pattern(pages[i], page_size, pattern);
	}
	printf("  wrote inverse\n");

	for (int i = 0; i < allocated; i++) {
		uint32_t pattern = ~(0xdead0000 | (i & 0xffff));
		int errs = verify_pattern(pages[i], page_size, pattern, i);
		total_errors += errs;
	}

	/* Phase 4: Walking ones */
	printf("phase 4: walking ones\n");
	for (int bit = 0; bit < 32; bit++) {
		uint32_t pattern = 1u << bit;
		for (int i = 0; i < allocated; i++)
			fill_pattern(pages[i], page_size, pattern);
		for (int i = 0; i < allocated; i++) {
			int errs = verify_pattern(pages[i], page_size,
						  pattern, i);
			total_errors += errs;
		}
		if (total_errors > 100) {
			printf("  too many errors, stopping early\n");
			break;
		}
	}

	/* Cleanup */
	for (int i = 0; i < allocated; i++)
		munmap(pages[i], page_size);
	free(pages);

	printf("DONE: %d pages tested, %d total errors\n",
	       allocated, total_errors);
	return total_errors > 0 ? 1 : 0;
}
