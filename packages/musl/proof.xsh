use archive
use pm.sources
use pm.target as pm_target
use pm.types

error ScriptError = Failed(kind: Str, message: Str)

proc ensure(condition: Bool, kind: Str, message: Str) {
  if ! condition {
    Err(ScriptError.Failed(kind:, message:))?
  }
}

pure elf_machine_name(target: types.Target) -> Result[Str, Error] {
  match target {
    types.Aarch64LinuxMusl => "AArch64"
    types.X86_64LinuxMusl => "X86-64"
    types.TargetReserved => Err(types.PmError.PackageContract("unsupported ELF target"))
  }
}

proc build_root_path() -> Result[Path] {
  let build_root_value = (e"XSH_PM_BUILD_ROOT" ?? "").trim()
  ensure(build_root_value != "", "proof-musl", "XSH_PM_BUILD_ROOT is required for native-cross proof")
  fp"{build_root_value}"
}

proc cross_cc(default_cc: Path, build_arch: Str, target_arch: Str) -> Result[Path] {
  return default_cc when build_arch == target_arch

  let build_root = build_root_path()?
  fp"{build_root}/usr/lib/llvm23/bin/clang-23"
}

proc repository_root() -> Result[Path] {
  let module_path = (e"XSH_MODULE_PATH" ?? "").trim()
  var candidates: List[Str] = if module_path != "" { module_path.split(":") } else { [] }
  candidates += ["."]
  for candidate in candidates {
    let root = fp"{candidate}"
    return root.resolve()? when fp"{root}/packages/musl/PKGBUILD.xsh".exists()
  }
  Err(ScriptError.Failed(kind: "proof-musl", message: "cannot locate the Laputa repository root"))?
}

proc host_compiler() -> Result[Path] {
  let host_path = (e"XSH_PM_PROOF_HOST_PATH" ?? "").trim()
  for entry in host_path.split(":") {
    continue when entry == ""
    let candidate = fp"{entry}/cc"
    return candidate when candidate.exists()
  }
  process.which("cc")
}

proc compile_static_program(
  cc: Path,
  rootfs: Path,
  source: Path,
  program: Path,
  triple: Str,
  builtins: Path,
) {
  let lib_dir = fp"{rootfs}/usr/lib"
  run $cc f"--target={triple}" f"--sysroot={rootfs}" "-static" "-nostdlib" \
    fp"{lib_dir}/crt1.o" fp"{lib_dir}/crti.o" $source \
    "-Wl,--wrap=sendto" "-Wl,--wrap=poll" "-Wl,--wrap=recvmsg" \
    f"-L{lib_dir}" "-lc" $builtins fp"{lib_dir}/crtn.o" "-o" $program
}

proc write_floatscan_reference(text: Str, dir: Path, guarded: Bool) {
  dir.mkdir(true)
  fp"{dir}/stdio.h".write(
    """#ifndef REF_STDIO_H
#define REF_STDIO_H
#include <stddef.h>
typedef struct RefFile FILE;
#define EOF (-1)
#endif
""",
  )
  fp"{dir}/shgetc.h".write(
    """#ifndef REF_SHGETC_H
#define REF_SHGETC_H
#include "stdio.h"
struct RefFile {
  unsigned char *rpos, *rend, *buf, *shend;
  long shlim, shcnt;
};
void __shlim(FILE *, long);
int __shgetc(FILE *);
int __uflow(FILE *);
#define shcnt(f) ((f)->shcnt + ((f)->rpos - (f)->buf))
#define shlim(f, lim) __shlim((f), (lim))
#define shgetc(f) (((f)->rpos != (f)->shend) ? *(f)->rpos++ : __shgetc(f))
#define shunget(f) ((f)->shlim>=0 ? (void)(f)->rpos-- : (void)0)
#define sh_fromstring(f, s) ((f)->buf = (f)->rpos = (void *)(s), (f)->rend = (void*)-1)
#endif
""",
  )
  fp"{dir}/floatscan.h".write(
    """#ifndef REF_FLOATSCAN_H
#define REF_FLOATSCAN_H
#include <stdint.h>
#include "stdio.h"
long double __floatscan(FILE *, int, int);
uint32_t *guarded_mantissa(void);
#endif
""",
  )
  fp"{dir}/ref.c".write(
    """#include <float.h>
#include <signal.h>
#include <stddef.h>
#include <stdint.h>
#include <string.h>
#include <sys/mman.h>
#include <unistd.h>
#include "shgetc.h"
#include "floatscan.h"

int snprintf(char *, size_t, const char *, ...);
ssize_t write(int, const void *, size_t);

void __shlim(FILE *f, long lim) {
  f->shlim = lim;
  f->shcnt = f->buf - f->rpos;
  if (lim && f->rend - f->rpos > lim)
    f->shend = f->rpos + lim;
  else
    f->shend = f->rend;
}

int __shgetc(FILE *f) {
  int c;
  long cnt = shcnt(f);
  if (f->shlim && cnt >= f->shlim || (c = __uflow(f)) < 0) {
    f->shcnt = f->buf - f->rpos + cnt;
    f->shend = f->rpos;
    f->shlim = -1;
    return EOF;
  }
  cnt++;
  if (f->shlim && f->rend - f->rpos > f->shlim - cnt)
    f->shend = f->rpos + (f->shlim - cnt);
  else
    f->shend = f->rend;
  f->shcnt = f->buf - f->rpos + cnt;
  if (f->rpos <= f->buf) f->rpos[-1] = c;
  return c;
}

int __uflow(FILE *f) {
  (void)f;
  return EOF;
}

#ifndef REF_ASAN
static unsigned char *guard_base;
static unsigned char *guard_data;

uint32_t *guarded_mantissa(void) {
  if (guard_data) return (uint32_t *)guard_data;
  long page = sysconf(_SC_PAGESIZE);
  if (page <= 0) _exit(90);
  size_t data = 65536;
  data = (data + (size_t)page - 1) & ~((size_t)page - 1);
  size_t total = data + 2 * (size_t)page;
  unsigned char *base = mmap(0, total, PROT_NONE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
  if (base == MAP_FAILED) _exit(91);
  if (mprotect(base + page, data, PROT_READ | PROT_WRITE)) _exit(92);
  guard_base = base;
  guard_data = base + page;
  return (uint32_t *)guard_data;
}

static void on_segv(int sig, siginfo_t *info, void *ctx) {
  (void)sig;
  (void)ctx;
  unsigned char *addr = info->si_addr;
  if (addr >= guard_base && addr < guard_data) _exit(42);
  _exit(43);
}
#endif

static long double ref_strtold(const char *s, char **end) {
  FILE f;
  sh_fromstring(&f, s);
  shlim(&f, 0);
  long double value = __floatscan(&f, 2, 1);
  long cnt = shcnt(&f);
  if (end) *end = cnt ? (char *)s + cnt : (char *)s;
  return value;
}

int main(void) {
#ifndef REF_ASAN
  struct sigaction action;
  memset(&action, 0, sizeof action);
  action.sa_sigaction = on_segv;
  action.sa_flags = SA_SIGINFO;
  if (sigaction(SIGSEGV, &action, 0)) _exit(93);
#endif
  const char *text = "710542735760100185871124267578125e-33";
  char *end = 0;
  long double value = ref_strtold(text, &end);
  char buffer[128];
  int n = snprintf(buffer, sizeof buffer, "%La %ld", value, (long)(end - text));
  if (n < 0 || (size_t)n >= sizeof buffer) _exit(94);
  write(1, buffer, (size_t)n);
  char newline = 10;
  write(1, &newline, 1);
  return 0;
}
""",
  )
  var source = text
  if guarded {
    let instrumented = source.replace("uint32_t x[KMAX];", with: "uint32_t *x = guarded_mantissa();")
    ensure(instrumented != source, "proof-musl-floatscan", "could not instrument the reference mantissa buffer")
    source = instrumented
  }
  fp"{dir}/floatscan.c".write(source)
}

proc compile_floatscan_reference(cc: Path, dir: Path, asan: Bool, builtins: Path) {
  if asan {
    run $cc "-fsanitize=address" "-g" "-O1" f"-I{dir}" fp"{dir}/ref.c" fp"{dir}/floatscan.c" "-lm" $builtins "-o" fp"{dir}/ref"
  } else {
    run $cc "-g" "-O1" f"-I{dir}" fp"{dir}/ref.c" fp"{dir}/floatscan.c" "-lm" $builtins "-o" fp"{dir}/ref"
  }
}

pure packaged_compiler_rt_builtins(rootfs: Path, arch: Str) -> Path {
  fp"{rootfs}/usr/lib/libclang_rt.builtins-{arch}.a"
}

proc compile_program(
  cc: Path,
  rootfs: Path,
  source: Path,
  program: Path,
  triple: Str,
  dynlinker: Path,
  build_arch: Str,
  target_arch: Str,
) {
  let include_dir = fp"{rootfs}/usr/include"
  let lib_dir = fp"{rootfs}/usr/lib"

  if build_arch == target_arch {
    let builtins = packaged_compiler_rt_builtins(rootfs, target_arch)
    run $cc f"--target={triple}" f"--sysroot={rootfs}" "-dynamic" f"-I{include_dir}" f"-L{lib_dir}" \
      f"-Wl,-rpath,{lib_dir}" f"-Wl,-dynamic-linker,{dynlinker}" $source $builtins "-o" $program
    return
  }

  let build_root = build_root_path()?

  env ({
    LD_LIBRARY_PATH: f"{build_root}/usr/lib:{build_root}/usr/lib/llvm23/lib",
    PATH: f"{build_root}/usr/lib/llvm-toolchain/bin:{build_root}/usr/bin:{e"PATH" ?? ""}",
  }) {
    run $cc f"--target={triple}" f"--sysroot={rootfs}" "-fuse-ld=lld" "-nostdlib" fp"{lib_dir}/Scrt1.o" \
      fp"{lib_dir}/crti.o" $source f"-L{lib_dir}" "-lc" fp"{lib_dir}/crtn.o" f"-Wl,-rpath,{lib_dir}" \
      f"-Wl,-dynamic-linker,{dynlinker}" "-o" $program
  }
}

proc run_regression(dynlinker: Path, program: Path, kind: Str) {
  let result = run.capture --text $dynlinker $program
  ensure(result.status.ok, kind, f"{kind} regression failed:\n{result.stdout.trim()}\n{result.stderr.trim()}")
  print result.stdout.trim()
}

proc main(rootfs = p"/rootfs") [fs, process, env, error] -> Result[Unit, Error] {
  let target = pm_target.recipe_target()?
  let arch = types.pm_target_arch(target)
  let build_arch = types.pm_target_arch(pm_target.build_target()?)
  let triple = f"{arch}-linux-musl"
  let ldso = f"ld-musl-{arch}.so.1"
  let default_cc = process.which("cc")?
  let cc = cross_cc(default_cc, build_arch, arch)?
  let builtins = packaged_compiler_rt_builtins(rootfs, arch)
  if build_arch == arch {
    ensure(builtins.exists()? and builtins.is_file()?, "proof-musl", f"missing packaged compiler-rt builtins: {builtins}")
  }
  let readelf = process.which("readelf")?
  tempdir tmp at fp"{rootfs}/var/tmp/proof-musl" {
    let hello_src = fp"{tmp}/hello.c"

    hello_src.write(
      """#define _GNU_SOURCE
#include <sched.h>
#include <stdio.h>
/* Linking takes clone's address, so a libc that lost the public clone()
   wrapper (src/linux/clone.c) to an arch file of the same name fails here. */
int (*volatile clone_entry)(int (*)(void *), void *, int, void *, ...) = clone;
int main(void) { puts(clone_entry ? "hello musl" : "no clone"); return 0; }
""",
    )

    let regcomp_src = fp"{tmp}/regcomp.c"

    regcomp_src.write(
      """#include <regex.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>
#include <sys/resource.h>
#include <sys/wait.h>

enum { INPUT_LIMIT = 1024000, CASES = 10 };

static const char *names[CASES] = {
  "ordinary patterns compile and match",
  "pattern at the 1024000-byte input limit is refused",
  "pattern past the input limit is refused",
  "nested {255} repetitions are refused",
  "nested {255,} alternation repetitions are refused",
  "three nested {255} repetitions are refused",
  "100000 literals compile in an 8 MiB stack",
  "150000 literals compile in an 8 MiB stack",
  "200000 literals compile in an 8 MiB stack",
  "300000 literals compile in an 8 MiB stack",
};

static void say(const char *msg) {
  puts(msg);
  fflush(stdout);
}

static double now(void) {
  struct timespec ts;
  clock_gettime(CLOCK_MONOTONIC, &ts);
  return ts.tv_sec + ts.tv_nsec / 1e9;
}

static int ordinary(void) {
  regex_t re;
  if (regcomp(&re, "^(ab|cd)+x{2,3}[[:digit:]]*$", REG_EXTENDED | REG_NOSUB)) return 1;
  int hit = regexec(&re, "abcdxx12", 0, 0, 0);
  int miss = regexec(&re, "abcdx12", 0, 0, 0);
  regfree(&re);
  if (hit != 0 || miss != REG_NOMATCH) return 2;

  regmatch_t m[2];
  if (regcomp(&re, "^((a{2}){3}){4}$", REG_EXTENDED)) return 3;
  char text[25];
  memset(text, 'a', 24);
  text[24] = 0;
  int full = regexec(&re, text, 2, m, 0);
  text[23] = 'b';
  int broken = regexec(&re, text, 0, 0, 0);
  regfree(&re);
  if (full != 0 || m[0].rm_so != 0 || m[0].rm_eo != 24 || m[1].rm_eo != 24) return 4;
  return broken == REG_NOMATCH ? 0 : 5;
}

static int oversize(size_t n) {
  char *pattern = malloc(n + 1);
  if (!pattern) return 1;
  memset(pattern, 'a', n);
  pattern[n] = 0;
  regex_t re;
  double start = now();
  int rc = regcomp(&re, pattern, REG_EXTENDED | REG_NOSUB);
  double took = now() - start;
  if (rc == 0) regfree(&re);
  if (rc != REG_ESPACE) return 2;
  return took < 5.0 ? 0 : 3;
}

static int nested(const char *pattern) {
  struct rlimit cap = { 1UL << 30, 1UL << 30 };
  if (setrlimit(RLIMIT_AS, &cap)) return 1;
  regex_t re;
  int rc = regcomp(&re, pattern, REG_EXTENDED);
  if (rc == 0) {
    regfree(&re);
    return 2;
  }
  return rc == REG_ESPACE ? 0 : 3;
}

static int long_literal(size_t n) {
  struct rlimit cap = { 8UL << 20, 8UL << 20 };
  if (setrlimit(RLIMIT_STACK, &cap)) return 1;
  char *pattern = malloc(n + 1);
  if (!pattern) return 2;
  memset(pattern, 'a', n);
  pattern[n] = 0;
  regex_t re;
  if (regcomp(&re, pattern, REG_EXTENDED | REG_NOSUB)) return 3;
  int miss = regexec(&re, "aaa", 0, 0, 0);
  regfree(&re);
  return miss == REG_NOMATCH ? 0 : 4;
}

static int run_case(int id) {
  switch (id) {
  case 0: return ordinary();
  case 1: return oversize(INPUT_LIMIT);
  case 2: return oversize(2 * INPUT_LIMIT);
  case 3: return nested("(((a{255}){255}){255}){255}");
  case 4: return nested("((a|b*){255,}){255,}");
  case 5: return nested("((a{255}){255}){255}");
  case 6: return long_literal(100000);
  case 7: return long_literal(150000);
  case 8: return long_literal(200000);
  case 9: return long_literal(300000);
  }
  return 99;
}

int main(void) {
  int failed = 0;
  for (int id = 0; id < CASES; id++) {
    pid_t pid = fork();
    if (pid < 0) return 2;
    if (pid == 0) {
      alarm(60);
      _exit(run_case(id));
    }
    int st = 0;
    if (waitpid(pid, &st, 0) != pid) return 2;
    char line[200];
    if (WIFEXITED(st) && WEXITSTATUS(st) == 0) {
      snprintf(line, sizeof line, "ok: %s", names[id]);
    } else if (WIFSIGNALED(st)) {
      snprintf(line, sizeof line, "FAIL: %s: killed by signal %d", names[id], WTERMSIG(st));
      failed++;
    } else {
      snprintf(line, sizeof line, "FAIL: %s: exit %d", names[id], WEXITSTATUS(st));
      failed++;
    }
    say(line);
  }
  return failed ? 1 : 0;
}
""",
    )

    let iconv_src = fp"{tmp}/gb18030.c"

    iconv_src.write(
      """#include <errno.h>
#include <iconv.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>
#include <sys/wait.h>

enum { CASES = 5, FLOOD_CHARS = 1000000, BMP_FOUR_BYTE = 39420 };

static const char *names[CASES] = {
  "four-byte sequences at the range edges decode to the right characters",
  "every four-byte BMP sequence decodes in order without surrogates",
  "supplementary-plane sequences decode linearly and stop at U+10FFFF",
  "malformed and truncated sequences are refused",
  "1000000 worst-case four-byte characters decode within the time bound",
};

static void say(const char *msg) {
  puts(msg);
  fflush(stdout);
}

static double now(void) {
  struct timespec ts;
  clock_gettime(CLOCK_MONOTONIC, &ts);
  return ts.tv_sec + ts.tv_nsec / 1e9;
}

static iconv_t gb18030(void) {
  iconv_t cd = iconv_open("UTF-32LE", "GB18030");
  if (cd == (iconv_t)-1) _exit(90);
  return cd;
}

static long decode(iconv_t cd, const unsigned char *bytes, size_t len) {
  unsigned char out[8];
  char *ip = (char *)bytes;
  char *op = (char *)out;
  size_t il = len;
  size_t ol = sizeof out;
  iconv(cd, 0, 0, 0, 0);
  if (iconv(cd, &ip, &il, &op, &ol) == (size_t)-1) return errno == EINVAL ? -2 : -1;
  if (il != 0 || ol != sizeof out - 4) return -3;
  return (long)out[0] | (long)out[1] << 8 | (long)out[2] << 16 | (long)out[3] << 24;
}

static long four(iconv_t cd, int a, int b, int c, int d) {
  unsigned char bytes[4] = { a, b, c, d };
  return decode(cd, bytes, 4);
}

static int edges(void) {
  iconv_t cd = gb18030();
  if (four(cd, 0x81, 0x30, 0x81, 0x30) != 0x80) return 1;
  if (four(cd, 0x83, 0x36, 0xc7, 0x38) != 0xd7ff) return 2;
  if (four(cd, 0x84, 0x31, 0xa4, 0x39) != 0xffff) return 3;
  if (four(cd, 0x90, 0x30, 0x81, 0x30) != 0x10000) return 4;
  if (four(cd, 0x90, 0x30, 0x81, 0x31) != 0x10001) return 5;
  if (four(cd, 0xe3, 0x32, 0x9a, 0x35) != 0x10ffff) return 6;
  return 0;
}

static int bmp(void) {
  iconv_t cd = gb18030();
  long prev = -1;
  int count = 0;
  for (int a = 0x81; a <= 0x84; a++)
    for (int b = 0x30; b <= 0x39; b++)
      for (int c = 0x81; c <= 0xfe; c++)
        for (int d = 0x30; d <= 0x39; d++) {
          if (a == 0x84 && (b > 0x31 || (b == 0x31 && (c > 0xa4 || (c == 0xa4 && d > 0x39))))) goto done;
          long cp = four(cd, a, b, c, d);
          if (cp < 0x80 || cp > 0xffff) return 1;
          if (cp >= 0xd800 && cp <= 0xdfff) return 2;
          if (cp <= prev) return 3;
          prev = cp;
          count++;
        }
done:
  if (prev != 0xffff) return 4;
  return count == BMP_FOUR_BYTE ? 0 : 5;
}

static int supplementary(void) {
  iconv_t cd = gb18030();
  for (long i = 0; i < 0x100000; i += i < 64 ? 1 : 4097) {
    long pair = i / 1260;
    long rest = i % 1260;
    int a = 0x90 + pair / 10;
    int b = 0x30 + pair % 10;
    int c = 0x81 + rest / 10;
    int d = 0x30 + rest % 10;
    if (four(cd, a, b, c, d) != 0x10000 + i) return 1;
  }
  if (four(cd, 0xe3, 0x32, 0x9a, 0x36) != -1) return 2;
  if (four(cd, 0x84, 0x31, 0xa5, 0x30) != -1) return 3;
  return 0;
}

static int malformed(void) {
  iconv_t cd = gb18030();
  unsigned char shortseq[3] = { 0x84, 0x31, 0xa4 };
  if (decode(cd, shortseq, 3) != -2) return 1;
  if (four(cd, 0x84, 0x31, 0xa4, 0x3a) != -1) return 2;
  if (four(cd, 0x84, 0x31, 0x7f, 0x30) != -1) return 3;
  if (four(cd, 0xff, 0x30, 0x81, 0x30) != -1) return 4;
  return 0;
}

static int flood(void) {
  iconv_t cd = gb18030();
  size_t n = FLOOD_CHARS;
  unsigned char *in = malloc(4 * n);
  unsigned char *out = malloc(4 * n);
  if (!in || !out) return 1;
  for (size_t i = 0; i < n; i++) {
    in[4 * i] = 0x84;
    in[4 * i + 1] = 0x31;
    in[4 * i + 2] = 0xa4;
    in[4 * i + 3] = 0x39;
  }
  char *ip = (char *)in;
  char *op = (char *)out;
  size_t il = 4 * n;
  size_t ol = 4 * n;
  double start = now();
  size_t rc = iconv(cd, &ip, &il, &op, &ol);
  double took = now() - start;
  if (took >= 2.0) return 2;
  if (rc == (size_t)-1 || il != 0 || ol != 0) return 3;
  for (size_t i = 0; i < n; i++)
    if (out[4 * i] != 0xff || out[4 * i + 1] != 0xff || out[4 * i + 2] != 0 || out[4 * i + 3] != 0) return 4;
  return 0;
}

static int run_case(int id) {
  switch (id) {
  case 0: return edges();
  case 1: return bmp();
  case 2: return supplementary();
  case 3: return malformed();
  case 4: return flood();
  }
  return 99;
}

int main(void) {
  int failed = 0;
  for (int id = 0; id < CASES; id++) {
    pid_t pid = fork();
    if (pid < 0) return 2;
    if (pid == 0) {
      alarm(60);
      _exit(run_case(id));
    }
    int st = 0;
    if (waitpid(pid, &st, 0) != pid) return 2;
    char line[200];
    if (WIFEXITED(st) && WEXITSTATUS(st) == 0) {
      snprintf(line, sizeof line, "ok: %s", names[id]);
    } else if (WIFSIGNALED(st)) {
      snprintf(line, sizeof line, "FAIL: %s: killed by signal %d", names[id], WTERMSIG(st));
      failed++;
    } else {
      snprintf(line, sizeof line, "FAIL: %s: exit %d", names[id], WEXITSTATUS(st));
      failed++;
    }
    say(line);
  }
  return failed ? 1 : 0;
}
""",
    )

    let floatscan_src = fp"{tmp}/floatscan.c"

    floatscan_src.write(
      """#include <stddef.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

struct Case { const char *input; const char *stop; long double expect; };
#define C(s, stop, lit) { s, stop, lit##L }

static const struct Case cases[] = {
  C("710542735760100185871124267578125e-33", "", 710542735760100185871124267578125e-33),
  C("710542735760100185871124267578124e-33", "", 710542735760100185871124267578124e-33),
  C("710542735760100185871124267578126e-33", "", 710542735760100185871124267578126e-33),
  C("7105427357601001858711242675781251e-34", "", 7105427357601001858711242675781251e-34),
  C("7105427357601001858711242675781249e-34", "", 7105427357601001858711242675781249e-34),
  C("7.10542735760100185871124267578125e-32", "", 7.10542735760100185871124267578125e-32),
  C("0x1.6bcc41e9p-1", "", 0x1.6bcc41e9p-1),
  C("-710542735760100185871124267578125e-33", "", -710542735760100185871124267578125e-33),
  C("  710542735760100185871124267578125e-33tail", "tail", 710542735760100185871124267578125e-33),
};

int main(void) {
  int failed = 0;
  for (size_t i = 0; i < sizeof cases / sizeof cases[0]; i++) {
    char *end = 0;
    long double got = strtold(cases[i].input, &end);
    const char *want_end = cases[i].input + strlen(cases[i].input) - strlen(cases[i].stop);
    if (!(got == cases[i].expect) || end != want_end) {
      printf("FAIL %zu: got %La end=%td want %La end=%td\\n", i, got,
             (ptrdiff_t)(end - cases[i].input), cases[i].expect,
             (ptrdiff_t)(want_end - cases[i].input));
      failed++;
    }
  }
  long double scanned = 0;
  if (sscanf("710542735760100185871124267578125e-33", "%Lf", &scanned) != 1 ||
      !(scanned == cases[0].expect)) {
    printf("FAIL sscanf: %La\\n", scanned);
    failed++;
  }
  printf("floatscan %s\\n", failed ? "FAILED" : "ok");
  return failed != 0;
}
""",
    )

    let underflow_src = fp"{tmp}/underflow.c"
    underflow_src.write(
      """#include <errno.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static int double_case(const char *input, uint64_t expected, int expected_errno) {
  char *end;
  errno = 0;
  double value = strtod(input, &end);
  int error = errno;
  uint64_t bits;
  memcpy(&bits, &value, sizeof bits);
  if (*end || bits != expected || error != expected_errno) {
    printf("strtod %s: bits=%llx errno=%d\\n", input, (unsigned long long)bits, error);
    return 1;
  }
  return 0;
}

static int float_case(const char *input, uint32_t expected, int expected_errno) {
  char *end;
  errno = 0;
  float value = strtof(input, &end);
  int error = errno;
  uint32_t bits;
  memcpy(&bits, &value, sizeof bits);
  if (*end || bits != expected || error != expected_errno) {
    printf("strtof %s: bits=%x errno=%d\\n", input, bits, error);
    return 1;
  }
  return 0;
}

int main(void) {
  int failures = 0;
  failures += double_case("4.9406564584124654e-324", 1, ERANGE);
  failures += double_case("5e-324", 1, ERANGE);
  failures += double_case("1e-324", 0, ERANGE);
  failures += double_case("2.2250738585072014e-308", UINT64_C(0x0010000000000000), 0);
  failures += double_case("1e999", UINT64_C(0x7ff0000000000000), ERANGE);
  failures += double_case("0", 0, 0);
  failures += float_case("1.4012984e-45", 1, ERANGE);
  failures += float_case("1.5e-45", 1, ERANGE);
  failures += float_case("1e-46", 0, ERANGE);
  failures += float_case("1e99", UINT32_C(0x7f800000), ERANGE);
  if (failures) return 1;
  puts("decimal underflow ok");
  return 0;
}
""",
    )

    let resolver_src = fp"{tmp}/resolver.c"

    resolver_src.write(
      """#include <arpa/inet.h>
#include <netinet/in.h>
#include <poll.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <sys/socket.h>
#include <time.h>
#include <unistd.h>

#define MAXNS 3
struct address { int family; unsigned scopeid; uint8_t addr[16]; int sortkey; };
struct resolvconf { struct address ns[MAXNS]; unsigned nns, attempts, ndots; unsigned timeout; };
extern int __res_msend_rc(int, const unsigned char *const *, const int *, unsigned char *const *, int *, int, const struct resolvconf *);
extern int __real_poll(struct pollfd *, nfds_t, int);

static int sends;
static unsigned char reply[512];
static int reply_len;

int __wrap_sendto(int fd, const void *buf, size_t len, int flags, const struct sockaddr *dest, socklen_t addrlen) {
  (void)fd; (void)flags; (void)dest; (void)addrlen;
  sends++;
  if (sends >= 2 && !reply_len && len >= 12) {
    memcpy(reply, buf, len);
    reply[2] = 0x81; reply[3] = 0x80;
    reply[6] = 0; reply[7] = 1;
    reply[8] = reply[9] = reply[10] = reply[11] = 0;
    reply_len = (int)len;
  }
  return (int)len;
}

int __wrap_poll(struct pollfd *fds, nfds_t nfds, int timeout) {
  if (reply_len) {
    for (nfds_t i = 0; i < nfds; i++) if (fds[i].fd >= 0 && (fds[i].events & POLLIN)) {
      fds[i].revents = POLLIN;
      return 1;
    }
  }
  return __real_poll(fds, nfds, timeout);
}

ssize_t __wrap_recvmsg(int fd, struct msghdr *msg, int flags) {
  (void)fd; (void)flags;
  if (!reply_len) return -1;
  struct sockaddr_in *peer = msg->msg_name;
  memset(peer, 0, sizeof *peer);
  peer->sin_family = AF_INET;
  peer->sin_port = htons(53);
  peer->sin_addr.s_addr = htonl(0x7f000001);
  msg->msg_namelen = sizeof *peer;
  if (msg->msg_iovlen < 1 || msg->msg_iov[0].iov_len < (size_t)reply_len) return -1;
  memcpy(msg->msg_iov[0].iov_base, reply, reply_len);
  return reply_len;
}

static double now(void) {
  struct timespec ts;
  clock_gettime(CLOCK_MONOTONIC, &ts);
  return ts.tv_sec + ts.tv_nsec / 1e9;
}

static int run(const struct resolvconf *conf, unsigned char *answer, int *alen) {
  static const unsigned char query[] = {
    0x12, 0x34, 0x01, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
    7, 'e','x','a','m','p','l','e', 3, 'c','o','m', 0, 0, 1, 0, 1,
  };
  const unsigned char *queries[1] = { query };
  int qlens[1] = { sizeof query };
  unsigned char *answers[1] = { answer };
  return __res_msend_rc(1, queries, qlens, answers, alen, 512, conf);
}

int main(void) {
  struct resolvconf conf;
  memset(&conf, 0, sizeof conf);
  conf.nns = 1;
  conf.ns[0].family = AF_INET;
  conf.ns[0].addr[0] = 127; conf.ns[0].addr[3] = 1;
  conf.ndots = 1;

  unsigned char answer[512];
  int alen = 0;
  conf.attempts = 0; conf.timeout = 5;
  double start = now();
  int zero = run(&conf, answer, &alen);
  double zero_took = now() - start;
  if (zero != -1 || sends != 0 || zero_took >= 1.0) {
    printf("FAIL attempts:0 rc=%d sends=%d took=%.3f\\n", zero, sends, zero_took);
    return 1;
  }

  sends = 0; reply_len = 0; alen = 0;
  conf.attempts = 2; conf.timeout = 1;
  start = now();
  int retry = run(&conf, answer, &alen);
  double retry_took = now() - start;
  if (retry != 0 || sends != 2 || alen != reply_len || retry_took < 0.4 || retry_took > 3.0) {
    printf("FAIL attempts:2 rc=%d sends=%d alen=%d reply=%d took=%.3f\\n", retry, sends, alen, reply_len, retry_took);
    return 1;
  }

  printf("resolver ok: attempts:0 bounded %.3fs; attempts:2 retried %d times in %.3fs\\n",
         zero_took, sends, retry_took);
  return 0;
}
""",
    )

    let fnmatch_src = fp"{tmp}/fnmatch.c"
    fnmatch_src.write(
      """#include <fnmatch.h>
#include <locale.h>
#include <stdio.h>

int main(void) {
  if (!setlocale(LC_ALL, "C.UTF-8")) return 1;
  if (fnmatch("[a-éĀ]", "Ā", 0)) return 2;
  if (fnmatch("[z-a]", "z", 0) != FNM_NOMATCH) return 3;
  const char invalid[] = { 'a', (char)255, 0 };
  if (fnmatch("a", invalid, 0) != FNM_NOMATCH) return 4;
  if (fnmatch("[a-z]", "m", 0)) return 6;
  puts("fnmatch ok");
  return 0;
}
""",
    )

    let timer_src = fp"{tmp}/timer.c"
    timer_src.write(
      """#include <errno.h>
#include <pthread.h>
#include <signal.h>
#include <stdio.h>
#include <time.h>
#include <unistd.h>

static pthread_mutex_t mutex = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t condition = PTHREAD_COND_INITIALIZER;
static int delivered;

static void callback(union sigval value) {
  pthread_mutex_lock(&mutex);
  delivered = value.sival_int;
  pthread_cond_signal(&condition);
  pthread_mutex_unlock(&mutex);
}

int main(void) {
  alarm(10);
  struct sigevent event = { .sigev_notify = SIGEV_THREAD, .sigev_notify_function = callback, .sigev_value.sival_int = 42 };
  timer_t timer;
  if (timer_create(CLOCK_MONOTONIC, &event, &timer)) return 1;
  struct itimerspec value = { .it_value = { .tv_nsec = 1000000 } };
  if (timer_settime(timer, 0, &value, 0)) return 2;
  struct timespec deadline;
  if (clock_gettime(CLOCK_REALTIME, &deadline)) return 3;
  deadline.tv_sec += 5;
  pthread_mutex_lock(&mutex);
  while (!delivered) {
    if (pthread_cond_timedwait(&condition, &mutex, &deadline)) return 4;
  }
  int result = delivered;
  pthread_mutex_unlock(&mutex);
  if (result != 42 || timer_delete(timer)) return 5;
  errno = 0;
  if (timer_create((clockid_t)1234567, &event, &timer) != -1 || errno != EINVAL) return 6;
  puts("timer create ok");
  return 0;
}
""",
    )

    let upstream_src = fp"{tmp}/upstream.c"
    upstream_src.write(
      r"""#define _GNU_SOURCE
#include <errno.h>
#include <regex.h>
#include <stddef.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/wait.h>
#include <unistd.h>
#include <wchar.h>

/* An allocator that never frees, and that fails once at a chosen call. */
static max_align_t heap[1 << 18];
static size_t top;
static long calls, fail_at = -1;

static void *take(size_t n) {
  size_t units = n / sizeof *heap + 2;
  if (calls++ == fail_at || n > sizeof heap || units > sizeof heap / sizeof *heap - top) {
    errno = ENOMEM;
    return 0;
  }
  *(size_t *)(heap + top) = n;
  top += units;
  return heap + top - units + 1;
}
void *malloc(size_t n) { return take(n); }
void *calloc(size_t m, size_t n) {
  if (n && m > (size_t)-1 / n) return 0;
  void *p = take(m * n);
  return p ? memset(p, 0, m * n) : 0;
}
void free(void *p) {}
void *realloc(void *p, size_t n) {
  void *q = take(n);
  if (p && q) {
    size_t old = *(size_t *)((max_align_t *)p - 1);
    memcpy(q, p, old < n ? old : n);
  }
  return q;
}

/* Every allocation of regcomp fails in turn: it must say so, and not crash. */
static int regcomp_out_of_memory(void) {
  char pattern[128] = "";
  for (int i = 0; i < 32; i++) strcat(pattern, i % 7 == 6 ? "(a|)" : i % 2 ? "b|" : "a");
  for (long k = 0; k < 4000; k++) {
    regex_t re;
    size_t before = top;
    calls = 0;
    fail_at = k;
    int rc = regcomp(&re, pattern, REG_EXTENDED);
    int reached = calls > k;
    fail_at = -1;
    top = before;
    if (!reached) return rc || k < 100;
    if (rc != REG_ESPACE) return 2;
  }
  return 3;
}

static int getdelim_high_bit(void) {
  int fds[2];
  char text[90], *line = malloc(200);
  size_t size = 200;
  memset(text, 'a', sizeof text);
  text[50] = text[89] = '\xff';
  if (pipe(fds) || write(fds[1], text, sizeof text) != sizeof text || close(fds[1])) return 1;
  FILE *f = fdopen(fds[0], "r");
  if (!f || setvbuf(f, 0, _IONBF, 0)) return 2;
  if (getdelim(&line, &size, 0xff, f) != 51) return 3;
  return getdelim(&line, &size, 0xff, f) != 39;
}

static int wide_pointer(void) {
  char text[80];
  wchar_t wide[80];
  int value;
  if (snprintf(text, sizeof text, "%p", (void *)&value) != swprintf(wide, 80, L"%p", (void *)&value)) return 1;
  for (int i = 0; text[i]; i++) if ((wchar_t)text[i] != wide[i]) return 2;
  return 0;
}

int main(void) {
  struct { const char *name; int (*run)(void); } cases[] = {
    { "regcomp out of memory", regcomp_out_of_memory },
    { "getdelim high bit", getdelim_high_bit },
    { "wide pointer", wide_pointer },
  };
  int failed = 0;
  for (size_t i = 0; i < sizeof cases / sizeof *cases; i++) {
    pid_t pid = fork();
    if (!pid) _exit(cases[i].run());
    int status;
    if (pid < 0 || waitpid(pid, &status, 0) != pid || status) {
      fprintf(stderr, "%s: %s %d\n", cases[i].name, WIFSIGNALED(status) ? "signal" : "case", WIFSIGNALED(status) ? WTERMSIG(status) : WEXITSTATUS(status));
      failed = 1;
    }
  }
  if (!failed) puts("upstream fixes ok");
  return failed;
}
""",
    )

    let reported_src = fp"{tmp}/reported.c"
    reported_src.write(
      r"""#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <ftw.h>
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>
#include <wchar.h>

static int count_descriptors(void) {
  int n = 0;
  for (int fd = 0; fd < 100; fd++) n += fcntl(fd, F_GETFD) >= 0;
  return n;
}
static int stop(const char *path, const struct stat *st, int type, struct FTW *at) { return 7; }
static int go_on(const char *path, const struct stat *st, int type, struct FTW *at) { return 0; }

/* A walk that the callback ends, and one that meets its own ancestor, close what they opened. */
static int nftw_descriptors(void) {
  char dir[] = "nftwXXXXXX", link[32];
  if (!mkdtemp(dir)) return 1;
  snprintf(link, sizeof link, "%s/up", dir);
  if (symlink(".", link)) return 2;
  int before = count_descriptors(), rc = 0;
  for (int i = 0; i < 5; i++) {
    if (nftw(dir, stop, 8, 0) != 7 || nftw(dir, stop, 8, FTW_DEPTH) != 7) rc = 3;
    if (nftw(dir, go_on, 8, 0)) rc = 4;
  }
  if (count_descriptors() != before) rc = 5;
  unlink(link);
  rmdir(dir);
  return rc;
}

static int printf_precision(void) {
  char text[80];
  wchar_t wide[80];
  errno = 0;
  if (snprintf(text, 1, "%.*e", INT_MAX, 0.5) != -1 || errno != EOVERFLOW) return 1;
  if (snprintf(text, 1, "%.*e", INT_MAX - 3, 1e-300) != -1) return 2;
  if (snprintf(text, sizeof text, "%.*g", INT_MAX, 0.5) != 3 || strcmp(text, "0.5")) return 3;
  if (snprintf(text, sizeof text, "%.3e", 0.00012346) != 9 || strcmp(text, "1.235e-04")) return 4;
  errno = ENOENT;
  if (snprintf(text, sizeof text, "%.*1$m", 3) != 3 || strncmp(text, strerror(ENOENT), 3)) return 5;
  errno = ENOENT;
  if (swprintf(wide, 80, L"%.*1$m", 3) != 3) return 6;
  return 0;
}

static void put32(FILE *f, unsigned x) { for (int i = 24; i >= 0; i -= 8) fputc(x >> i & 255, f); }

/* One transition, from local mean time to UTC, as Africa/Abidjan has. */
static int single_transition(void) {
  char zone[PATH_MAX + 1] = ":";
  if (!getcwd(zone + 1, PATH_MAX - 8)) return 1;
  strcat(zone, "/zone");
  FILE *f = fopen(zone + 1, "w");
  if (!f) return 2;
  for (int wide = 0; wide < 2; wide++) {
    fputs("TZif2", f);
    for (int i = 0; i < 15; i++) fputc(0, f);
    put32(f, 0); put32(f, 0); put32(f, 0); put32(f, 1); put32(f, 2); put32(f, 8);
    if (wide) put32(f, -1u);
    put32(f, 2454967296u);
    fputc(1, f);
    put32(f, -968u); fputc(0, f); fputc(0, f);
    put32(f, 0); fputc(0, f); fputc(4, f);
    fwrite("LMT\0GMT", 1, 8, f);
  }
  fputs("\nGMT0\n", f);
  if (fclose(f)) return 3;
  setenv("TZ", zone, 1);
  tzset();
  unlink(zone + 1);
  time_t before = -1840000001, after = -1839999999;
  struct tm tm;
  if (!localtime_r(&before, &tm) || tm.tm_gmtoff != -968 || strcmp(tm.tm_zone, "LMT")) return 4;
  if (!localtime_r(&after, &tm) || tm.tm_gmtoff || strcmp(tm.tm_zone, "GMT")) return 5;
  return 0;
}

int main(void) {
  struct { const char *name; int (*run)(void); } cases[] = {
    { "nftw descriptors", nftw_descriptors },
    { "printf precision", printf_precision },
    { "single transition", single_transition },
  };
  int failed = 0;
  for (size_t i = 0; i < sizeof cases / sizeof *cases; i++) {
    pid_t pid = fork();
    if (!pid) _exit(cases[i].run());
    int status;
    if (pid < 0 || waitpid(pid, &status, 0) != pid || status) {
      fprintf(stderr, "%s: %s %d\n", cases[i].name, WIFSIGNALED(status) ? "signal" : "case", WIFSIGNALED(status) ? WTERMSIG(status) : WEXITSTATUS(status));
      failed = 1;
    }
  }
  if (!failed) puts("reported faults ok");
  return failed;
}
""",
    )

    let syscalls = fp"{rootfs}/usr/include/bits/syscall.h".read_text()?
    ensure("#define __NR_openat" in syscalls and "#define SYS_openat" in syscalls, "proof-musl", "bits/syscall.h lacks __NR_* or SYS_* names")

    let hello = fp"{tmp}/hello"
    let dynlinker = fp"{rootfs}/usr/lib/{ldso}"
    compile_program(cc, rootfs, hello_src, hello, triple, dynlinker, build_arch, arch)
    let header = run.text $readelf "-h" $hello
    ensure(elf_machine_name(target)? in header, "proof-musl", f"hello binary is not {arch}")

    let regcomp_prog = fp"{tmp}/regcomp"
    compile_program(cc, rootfs, regcomp_src, regcomp_prog, triple, dynlinker, build_arch, arch)
    let iconv_prog = fp"{tmp}/gb18030"
    compile_program(cc, rootfs, iconv_src, iconv_prog, triple, dynlinker, build_arch, arch)

    let fnmatch_prog = fp"{tmp}/fnmatch"
    compile_program(cc, rootfs, fnmatch_src, fnmatch_prog, triple, dynlinker, build_arch, arch)
    let upstream_prog = fp"{tmp}/upstream"
    compile_program(cc, rootfs, upstream_src, upstream_prog, triple, dynlinker, build_arch, arch)
    let timer_prog = fp"{tmp}/timer"
    compile_program(cc, rootfs, timer_src, timer_prog, triple, dynlinker, build_arch, arch)

    let reported_prog = fp"{tmp}/reported"
    compile_program(cc, rootfs, reported_src, reported_prog, triple, dynlinker, build_arch, arch)
    if build_arch == arch {
      run_regression(dynlinker, timer_prog, "proof-musl-timer")
      cd (tmp) { run_regression(dynlinker, reported_prog, "proof-musl-reported") }
      run_regression(dynlinker, fnmatch_prog, "proof-musl-fnmatch")
      cd (tmp) { run_regression(dynlinker, upstream_prog, "proof-musl-upstream") }
      let out = run.text $dynlinker $hello
      let trimmed = out.trim()

      if trimmed != "hello musl" {
        return Err(ScriptError.Failed(kind: "proof-musl", message: f"unexpected output: {trimmed}"))?
      }

      print "musl ok: "${trimmed}
      run_regression(dynlinker, regcomp_prog, "proof-musl-regcomp")
      run_regression(dynlinker, iconv_prog, "proof-musl-gb18030")

      let floatscan_prog = fp"{tmp}/floatscan-regression"
      compile_program(cc, rootfs, floatscan_src, floatscan_prog, triple, dynlinker, build_arch, arch)
      run_regression(dynlinker, floatscan_prog, "proof-musl-floatscan")
      let underflow_prog = fp"{tmp}/underflow"
      compile_program(cc, rootfs, underflow_src, underflow_prog, triple, dynlinker, build_arch, arch)
      run_regression(dynlinker, underflow_prog, "proof-musl-underflow")

      let resolver_prog = fp"{tmp}/resolver-regression"
      compile_static_program(cc, rootfs, resolver_src, resolver_prog, triple, builtins)
      let resolver_run = run.capture --text $resolver_prog
      ensure(resolver_run.status.ok, "proof-musl-resolver", f"resolver regression failed:\n{resolver_run.stdout.trim()}\n{resolver_run.stderr.trim()}")
      print resolver_run.stdout.trim()

      let repo = repository_root()?
      let cache = sources.source_cache_root(repo)?
      let tarball = sources.source_cache_entry(cache, "d585fd3b613c66151fc3249e8ed44f77020cb5e6c1e635a616d3f9f82460512a")
      ensure(tarball.exists()?, "proof-musl-floatscan", f"missing musl source tarball: {tarball}")
      let ref_source = fp"{tmp}/floatscan-source"
      ref_source.mkdir(true)
      archive.extract(tarball, ref_source, .Tar, strip_components: 1, collision: .Replace)
      let vulnerable_text = fp"{ref_source}/src/internal/floatscan.c".read_text()?
      let patched_line = "if ((a+i & MASK)==z) x[(z=(z+1 & MASK))-1] = 0;"
      let fixed_line = "if ((a+i & MASK)==z) x[z] = 0, z = z+1 & MASK;"
      let fixed_text = vulnerable_text.replace(patched_line, with: fixed_line)
      ensure(fixed_text != vulnerable_text, "proof-musl-floatscan", "could not apply the floatscan fix to the reference source")
      let host_cc = host_compiler()?
      let ref_root = fp"{tmp}/floatscan-reference"

      write_floatscan_reference(vulnerable_text, fp"{ref_root}/guard-vulnerable", true)
      compile_floatscan_reference(host_cc, fp"{ref_root}/guard-vulnerable", false, builtins)
      let guard_vuln_prog = fp"{ref_root}/guard-vulnerable/ref"
      let guard_vuln = run.capture --text $guard_vuln_prog
      ensure(!guard_vuln.status.ok, "proof-musl-floatscan", "guard-page reference accepted the out-of-bounds store")
      ensure(guard_vuln.status.exited(), "proof-musl-floatscan", "guard-page reference was signaled instead of reaching its guard")
      ensure(guard_vuln.status.exit_code()? == 42, "proof-musl-floatscan", f"guard-page reference exited {guard_vuln.status.exit_code()?} instead of hitting the guard")

      write_floatscan_reference(fixed_text, fp"{ref_root}/guard-fixed", true)
      compile_floatscan_reference(host_cc, fp"{ref_root}/guard-fixed", false, builtins)
      let guard_fixed_prog = fp"{ref_root}/guard-fixed/ref"
      let guard_fixed = run.capture --text $guard_fixed_prog
      ensure(guard_fixed.status.ok, "proof-musl-floatscan", f"fixed guard-page reference failed:\n{guard_fixed.stderr.trim()}")
      let guard_out = guard_fixed.stdout.trim()
      ensure(guard_out.starts_with("0x") and guard_out.ends_with(" 37"), "proof-musl-floatscan", f"fixed guard-page reference printed {guard_out}")

      let asan_probe_src = fp"{tmp}/asan-probe.c"
      asan_probe_src.write("int main(void) { return 0; }\n")
      let asan_probe = run.capture --text $host_cc "-fsanitize=address" $asan_probe_src "-o" fp"{tmp}/asan-probe"
      if asan_probe.status.ok {
        write_floatscan_reference(vulnerable_text, fp"{ref_root}/asan-vulnerable", false)
        compile_floatscan_reference(host_cc, fp"{ref_root}/asan-vulnerable", true, builtins)
        env ({ASAN_OPTIONS: "detect_leaks=0"}) {
          let asan_vuln = run.capture --text fp"{ref_root}/asan-vulnerable/ref"
          ensure(!asan_vuln.status.ok, "proof-musl-floatscan", "asan reference accepted the out-of-bounds store")
          ensure("stack-buffer-underflow" in asan_vuln.stderr, "proof-musl-floatscan", f"asan reference did not report the out-of-bounds store:\n{asan_vuln.stderr.trim()}")
        }
        write_floatscan_reference(fixed_text, fp"{ref_root}/asan-fixed", false)
        compile_floatscan_reference(host_cc, fp"{ref_root}/asan-fixed", true, builtins)
        env ({ASAN_OPTIONS: "detect_leaks=0"}) {
          let asan_fixed = run.capture --text fp"{ref_root}/asan-fixed/ref"
          ensure(asan_fixed.status.ok, "proof-musl-floatscan", f"fixed asan reference failed:\n{asan_fixed.stderr.trim()}")
          let asan_out = asan_fixed.stdout.trim()
          ensure(asan_out == guard_out, "proof-musl-floatscan", f"asan and guard references disagree: {asan_out} != {guard_out}")
        }
        print "musl ok: floatscan reference (asan)"
      } else {
        print "musl ok: floatscan reference (guard page)"
      }
    } else {
      print "musl ok: cross-built "${arch}
    }
  }
}
