#include <errno.h>
#include <fenv.h>
#include <inttypes.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static uint32_t bits32(float value) {
  uint32_t bits;
  memcpy(&bits, &value, sizeof bits);
  return bits;
}

static uint64_t bits64(double value) {
  uint64_t bits;
  memcpy(&bits, &value, sizeof bits);
  return bits;
}

static int corpus(const char *path) {
  FILE *file = fopen(path, "r");
  if (!file) { perror(path); return 1; }
  char line[256];
  size_t count = 0, failed = 0;
  while (fgets(line, sizeof line, file)) {
    unsigned short expected16;
    uint32_t expected32;
    uint64_t expected64;
    char input[128], trailing;
    if (sscanf(line, "%hx %" SCNx32 " %" SCNx64 " %127s %c", &expected16, &expected32, &expected64, input, &trailing) != 4) {
      fprintf(stderr, "invalid corpus row %zu\n", count + 1);
      fclose(file);
      return 1;
    }
    char *end32, *end64;
    uint32_t got32 = bits32(strtof(input, &end32));
    uint64_t got64 = bits64(strtod(input, &end64));
    count++;
    if (*end32 || *end64 || got32 != expected32 || got64 != expected64) {
      fprintf(stderr, "row %zu: %s f32=%08" PRIx32 " expected=%08" PRIx32 " f64=%016" PRIx64 " expected=%016" PRIx64 "\n", count, input, got32, expected32, got64, expected64);
      failed++;
    }
  }
  if (ferror(file) || fclose(file)) return 1;
  printf("decimal corpus: %zu cases, %zu failures\n", count, failed);
  return failed != 0 || !count;
}

struct FloatCase { const char *input; uint32_t bits[4]; int error[4]; };
struct DoubleCase { const char *input; uint64_t bits[4]; int error[4]; };
#define E ERANGE
static const struct FloatCase floats[] = {
  { "1.000000059604644775390625", {0x3f800000,0x3f800001,0x3f800000,0x3f800000}, {0,0,0,0} },
  { "-1.000000059604644775390625", {0xbf800000,0xbf800000,0xbf800001,0xbf800000}, {0,0,0,0} },
  { "1e-45", {1,1,0,0}, {E,E,E,E} },
  { "-1e-45", {0x80000001,0x80000000,0x80000001,0x80000000}, {E,E,E,E} },
  { "1.40129846432481707092372958328991613128026194187651577175706828388979108268586060148663818836212158203125e-45", {1,1,1,1}, {0,0,0,0} },
  { "1.1754943508222875e-38", {0x00800000,0x00800000,0x007fffff,0x007fffff}, {0,0,E,E} },
  { "0x1.fffffep-127", {0x00800000,0x00800000,0x007fffff,0x007fffff}, {0,0,E,E} },
  { "0x1p-126", {0x00800000,0x00800000,0x00800000,0x00800000}, {0,0,0,0} },
  { "1e99", {0x7f800000,0x7f800000,0x7f7fffff,0x7f7fffff}, {E,E,E,E} },
  { "0x1p-149", {1,1,1,1}, {0,0,0,0} },
  { "0x1.8p-149", {2,2,1,1}, {E,E,E,E} },
  { "0", {0,0,0,0}, {0,0,0,0} },
};
static const struct DoubleCase doubles[] = {
  { "1.00000000000000011102230246251565404236316680908203125", {UINT64_C(0x3ff0000000000000),UINT64_C(0x3ff0000000000001),UINT64_C(0x3ff0000000000000),UINT64_C(0x3ff0000000000000)}, {0,0,0,0} },
  { "1e-324", {0,1,0,0}, {E,E,E,E} },
  { "-1e-324", {UINT64_C(0x8000000000000000),UINT64_C(0x8000000000000000),UINT64_C(0x8000000000000001),UINT64_C(0x8000000000000000)}, {E,E,E,E} },
  { "2.2250738585072014e-308", {UINT64_C(0x0010000000000000),UINT64_C(0x0010000000000001),UINT64_C(0x0010000000000000),UINT64_C(0x0010000000000000)}, {0,0,0,0} },
  { "0x1.fffffffffffffp-1023", {UINT64_C(0x0010000000000000),UINT64_C(0x0010000000000000),UINT64_C(0x000fffffffffffff),UINT64_C(0x000fffffffffffff)}, {0,0,E,E} },
  { "0x1p-1022", {UINT64_C(0x0010000000000000),UINT64_C(0x0010000000000000),UINT64_C(0x0010000000000000),UINT64_C(0x0010000000000000)}, {0,0,0,0} },
  { "1e999", {UINT64_C(0x7ff0000000000000),UINT64_C(0x7ff0000000000000),UINT64_C(0x7fefffffffffffff),UINT64_C(0x7fefffffffffffff)}, {E,E,E,E} },
  { "0x1p-1074", {1,1,1,1}, {0,0,0,0} },
  { "0x1.8p-1074", {2,2,1,1}, {E,E,E,E} },
  { "0", {0,0,0,0}, {0,0,0,0} },
};

static int semantics(void) {
  static const int modes[] = {FE_TONEAREST, FE_UPWARD, FE_DOWNWARD, FE_TOWARDZERO};
  static const char *names[] = {"nearest", "upward", "downward", "toward-zero"};
  int failures = 0;
  for (size_t mode = 0; mode < 4; mode++) {
    if (fesetround(modes[mode])) return 1;
    for (size_t i = 0; i < sizeof floats / sizeof floats[0]; i++) {
      char *end;
      errno = 0;
      float value = strtof(floats[i].input, &end);
      int error = errno;
      uint32_t bits = bits32(value);
      if (*end || bits != floats[i].bits[mode] || error != floats[i].error[mode]) {
        printf("strtof %s %s bits=%08" PRIx32 " expected=%08" PRIx32 " errno=%d expected=%d\n", names[mode], floats[i].input, bits, floats[i].bits[mode], error, floats[i].error[mode]);
        failures++;
      }
    }
    for (size_t i = 0; i < sizeof doubles / sizeof doubles[0]; i++) {
      char *end;
      errno = 0;
      double value = strtod(doubles[i].input, &end);
      int error = errno;
      uint64_t bits = bits64(value);
      if (*end || bits != doubles[i].bits[mode] || error != doubles[i].error[mode]) {
        printf("strtod %s %s bits=%016" PRIx64 " expected=%016" PRIx64 " errno=%d expected=%d\n", names[mode], doubles[i].input, bits, doubles[i].bits[mode], error, doubles[i].error[mode]);
        failures++;
      }
    }
  }
  if (fesetround(FE_TONEAREST)) return 1;
  printf("rounding and errno: %d failures\n", failures);
  return failures != 0;
}

int main(int argc, char **argv) {
  if (argc == 3 && !strcmp(argv[1], "corpus")) return corpus(argv[2]);
  if (argc == 2 && !strcmp(argv[1], "semantics")) return semantics();
  fprintf(stderr, "usage: %s corpus PATH | semantics\n", argv[0]);
  return 2;
}
