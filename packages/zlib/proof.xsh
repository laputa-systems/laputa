use pm.proof
use pm.util as pm_util

error ScriptError = Failed(kind: Str, message: Str)

proc check(condition: Bool, kind: Str, message: Str) {
  if ! condition {
    Err(ScriptError.Failed(kind:, message:))?
  }
}

proc main(root = p"/rootfs") [fs, process, env, error] {
  let cc = process.which("cc")?
  tempdir tmp at fp"{root}/var/tmp/proof-zlib" {
    fp"{tmp}/proof-zlib.c".write(
      """#include <string.h>
#include <zlib.h>

int main(void) {
  const unsigned char input[] = "laputa zlib proof";
  unsigned char compressed[128];
  unsigned char output[128];
  uLongf compressed_len = sizeof(compressed);
  uLongf output_len = sizeof(output);

  if (compress(compressed, &compressed_len, input, strlen((const char *)input) + 1) != Z_OK) {
    return 1;
  }
  if (uncompress(output, &output_len, compressed, compressed_len) != Z_OK) {
    return 2;
  }
  return strcmp((const char *)output, (const char *)input) == 0 ? 0 : 3;
}
""",
    )

    let binary = fp"{tmp}/proof-zlib"
    let static_binary = fp"{tmp}/proof-zlib-static"
    run $cc fp"{tmp}/proof-zlib.c" f"-I{root}/usr/include" f"-L{root}/usr/lib" "-lz" "-o" $binary
    run $cc fp"{tmp}/proof-zlib.c" f"-I{root}/usr/include" fp"{root}/usr/lib/libz.a" "-o" $static_binary

    if pm_util.build_arch()? == pm_util.target_arch()? {
      env ({
        LD_LIBRARY_PATH: fp"{root}/usr/lib".display(),
      }) {
        run $binary
        run $static_binary
      }
    } else {
      proof.target_elf(root, p"usr/lib/libz.so", "zlib")
    }

    check(fp"{root}/usr/include/zlib.h".exists()?, "zlib", "missing zlib.h")
    check(fp"{root}/usr/lib/libz.so".exists()?, "zlib", "missing libz.so")
    check(fp"{root}/usr/lib/libz.a".exists()?, "zlib", "missing libz.a")
    print "zlib ok"
  }
}
