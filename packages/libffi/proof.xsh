##! XSH module `proof` package and build operations.
use pm.proof
use pm.util as pm_util

proc main(root = p"/rootfs") [fs, process, env, error] {
  proof.package_metadata(root, "libffi")
  proof.target_elf(root, p"usr/lib/libffi.so.8", "libffi")

  if pm_util.build_arch()? != pm_util.target_arch()? {
    print "libffi ok: cross-built"
    return
  }

  let ver = proof.package_version(root, "libffi")?
  let cc = process.which("cc")?
  let tmp = fp"{root}/var/tmp/proof-libffi"
  tmp.remove()
  tmp.mkdir(true)
  defer tmp.remove()

  fp"{tmp}/proof-libffi.c".write(
    """#include <string.h>
#include <ffi.h>

struct pair { long a; double b; };
struct big { long a, b, c; };
struct aligned { long a, b, c, d; } __attribute__((aligned(32)));

static long aggregates(long a, long b, long c, long d, long e, long f, long g, long h,
                       struct big big, __int128 wide, struct aligned aligned) {
  return a + 2*b + 3*c + 4*d + 5*e + 6*f + 7*g + 8*h + big.a + 2*big.b + 3*big.c +
    (long)wide + (long)(wide >> 64) + aligned.a + 2*aligned.b + 3*aligned.c + 4*aligned.d;
}

static void aggregates_closure(ffi_cif *cif, void *ret, void **args, void *data) {
  (void)cif;
  (void)data;
  *(long *)ret = aggregates(*(long *)args[0], *(long *)args[1], *(long *)args[2],
    *(long *)args[3], *(long *)args[4], *(long *)args[5], *(long *)args[6],
    *(long *)args[7], *(struct big *)args[8], *(__int128 *)args[9],
    *(struct aligned *)args[10]);
}

static struct pair make_pair(long a, double b) { struct pair p = {a, b}; return p; }
static long add3(long a, long b, long c) { return a + b + c; }

static long double mixed(long a, long b, long c, long d, long e, long f,
                         long g, long h, long i, long j, __int128 wide, long double k) {
  return a + 2*b + 3*c + 4*d + 5*e + 6*f + 7*g + 8*h + 9*i + 10*j + (long)(wide >> 64) + (long)wide + k;
}

static void mixed_closure(ffi_cif *cif, void *ret, void **args, void *data) {
  (void)cif;
  (void)data;
  *(long double *)ret = mixed(*(long *)args[0], *(long *)args[1], *(long *)args[2],
    *(long *)args[3], *(long *)args[4], *(long *)args[5], *(long *)args[6],
    *(long *)args[7], *(long *)args[8], *(long *)args[9], *(__int128 *)args[10],
    *(long double *)args[11]);
}

static void closure_body(ffi_cif *cif, void *ret, void **args, void *data) {
  (void)cif;
  *(ffi_arg *)ret = *(int *)args[0] * *(int *)data;
}

int main(int argc, char **argv) {
  if (argc != 2 || strcmp(ffi_get_version(), argv[1]) != 0) return 1;

  ffi_cif cif;
  ffi_type *longs[3] = {&ffi_type_slong, &ffi_type_slong, &ffi_type_slong};
  long x = 40, y = 1, z = 1, sum = 0;
  void *values[3] = {&x, &y, &z};
  if (ffi_prep_cif(&cif, FFI_DEFAULT_ABI, 3, &ffi_type_slong, longs) != FFI_OK) return 2;
  ffi_call(&cif, FFI_FN(add3), &sum, values);
  if (sum != 42) return 3;

  ffi_type *pair_fields[3] = {&ffi_type_slong, &ffi_type_double, NULL};
  ffi_type pair_type = {0, 0, FFI_TYPE_STRUCT, pair_fields};
  ffi_type *pair_args[2] = {&ffi_type_slong, &ffi_type_double};
  long pa = 7;
  double pb = 2.5;
  void *pair_values[2] = {&pa, &pb};
  struct pair got;
  if (ffi_prep_cif(&cif, FFI_DEFAULT_ABI, 2, &pair_type, pair_args) != FFI_OK) return 4;
  ffi_call(&cif, FFI_FN(make_pair), &got, pair_values);
  if (got.a != 7 || got.b != 2.5) return 5;

  void *code;
  ffi_closure *closure = ffi_closure_alloc(sizeof(ffi_closure), &code);
  if (closure == NULL) return 6;
  ffi_type *ints[1] = {&ffi_type_sint};
  int factor = 3;
  if (ffi_prep_cif(&cif, FFI_DEFAULT_ABI, 1, &ffi_type_sint, ints) != FFI_OK) return 7;
  if (ffi_prep_closure_loc(closure, &cif, closure_body, &factor, code) != FFI_OK) return 8;
  int result = ((int (*)(int))code)(14);
  ffi_closure_free(closure);
  if (result != 42) return 9;

  ffi_type *mixed_types[12] = {&ffi_type_slong, &ffi_type_slong, &ffi_type_slong,
    &ffi_type_slong, &ffi_type_slong, &ffi_type_slong, &ffi_type_slong,
    &ffi_type_slong, &ffi_type_slong, &ffi_type_slong, &ffi_type_sint128, &ffi_type_longdouble};
  long args[10] = {1, 2, 3, 4, 5, 6, 7, 8, 9, 10};
  __int128 wide = ((__int128)1 << 70) + 17;
  long double extra = 0.625L, actual = 0;
  void *mixed_values[12] = {&args[0], &args[1], &args[2], &args[3], &args[4],
    &args[5], &args[6], &args[7], &args[8], &args[9], &wide, &extra};
  long double expected = mixed(1, 2, 3, 4, 5, 6, 7, 8, 9, 10, wide, extra);
  if (ffi_prep_cif(&cif, FFI_DEFAULT_ABI, 12, &ffi_type_longdouble, mixed_types) != FFI_OK) return 10;
  ffi_call(&cif, FFI_FN(mixed), &actual, mixed_values);
  if (actual != expected) return 11;
  closure = ffi_closure_alloc(sizeof(ffi_closure), &code);
  if (closure == NULL) return 12;
  if (ffi_prep_closure_loc(closure, &cif, mixed_closure, NULL, code) != FFI_OK) return 13;
  actual = ((long double (*)(long, long, long, long, long, long, long, long, long,
                             long, __int128, long double))code)(1, 2, 3, 4, 5, 6, 7, 8, 9, 10, wide, extra);
  ffi_closure_free(closure);
  if (actual != expected) return 14;

  ffi_type *big_fields[4] = {&ffi_type_slong, &ffi_type_slong, &ffi_type_slong, NULL};
  ffi_type big_type = {0, 0, FFI_TYPE_STRUCT, big_fields};
  ffi_type *aligned_fields[5] = {&ffi_type_slong, &ffi_type_slong, &ffi_type_slong, &ffi_type_slong, NULL};
  ffi_type aligned_type = {sizeof(struct aligned), _Alignof(struct aligned), FFI_TYPE_STRUCT, aligned_fields};
  ffi_type *aggregate_types[11] = {&ffi_type_slong, &ffi_type_slong, &ffi_type_slong,
    &ffi_type_slong, &ffi_type_slong, &ffi_type_slong, &ffi_type_slong, &ffi_type_slong,
    &big_type, &ffi_type_sint128, &aligned_type};
  struct big large = {11, 12, 13};
  struct aligned aligned = {14, 15, 16, 17};
  void *aggregate_values[11] = {&args[0], &args[1], &args[2], &args[3], &args[4],
    &args[5], &args[6], &args[7], &large, &wide, &aligned};
  long aggregate_expected = aggregates(1, 2, 3, 4, 5, 6, 7, 8, large, wide, aligned);
  long aggregate_actual = 0;
  if (ffi_prep_cif(&cif, FFI_DEFAULT_ABI, 11, &ffi_type_slong, aggregate_types) != FFI_OK) return 15;
  ffi_call(&cif, FFI_FN(aggregates), &aggregate_actual, aggregate_values);
  if (aggregate_actual != aggregate_expected) return 16;
  closure = ffi_closure_alloc(sizeof(ffi_closure), &code);
  if (closure == NULL) return 17;
  if (ffi_prep_closure_loc(closure, &cif, aggregates_closure, NULL, code) != FFI_OK) return 18;
  aggregate_actual = ((long (*)(long, long, long, long, long, long, long, long,
                               struct big, __int128, struct aligned))code)(
    1, 2, 3, 4, 5, 6, 7, 8, large, wide, aligned);
  ffi_closure_free(closure);
  return aggregate_actual == aggregate_expected ? 0 : 19;
}
""",
  )

  let binary = fp"{tmp}/proof-libffi"
  run $cc fp"{tmp}/proof-libffi.c" f"-I{root}/usr/include" f"-L{root}/usr/lib" "-lffi" "-o" $binary

  env ({
    LD_LIBRARY_PATH: fp"{root}/usr/lib".display(),
  }) {
    run $binary $ver
  }

  let readelf = proof.readelf_tool()?
  let symbols = run.text $readelf "--dyn-syms" "-W" fp"{root}/usr/lib/libffi.so.8"

  for symbol in [
    "ffi_call@@LIBFFI_BASE_8.0",
    "ffi_closure_alloc@@LIBFFI_CLOSURE_8.0",
    "ffi_get_version@@LIBFFI_BASE_8.1",
    "ffi_type_sint128@@LIBFFI_INT128_8.3",
  ] {
    proof.ensure(symbol in symbols, "proof-libffi", f"libffi does not export {symbol}")
  }

  print f"libffi ok: {ver} calls, aligned aggregates, stack arguments, closures, versioned exports"
}
