##! XSH module `proof` package and build operations.
use pm.proof
use pm.util as pm_util

proc main(root = p"/rootfs") [fs, process, env, error] {
  proof.package_metadata(root, "expat")
  proof.target_elf(root, p"usr/lib/libexpat.so.1", "expat")

  if pm_util.build_arch()? != pm_util.target_arch()? {
    print "expat ok: cross-built"
    return
  }

  let cc = process.which("cc")?
  let tmp = fp"{root}/var/tmp/proof-expat"
  tmp.remove()
  tmp.mkdir(true)
  defer tmp.remove()

  fp"{tmp}/proof-expat.c".write(
    """#include <stdio.h>
#include <string.h>
#include <expat.h>

static int elements;
static int saw_attr;
static int subparser_ok;

static void XMLCALL on_start(void *data, const XML_Char *name, const XML_Char **attrs) {
  (void)data;
  elements++;
  if (strcmp(name, "urn:laputa interface") == 0 && attrs[0] != NULL && strcmp(attrs[1], "wl_seat") == 0) saw_attr = 1;
}

static void XMLCALL on_end(void *data, const XML_Char *name) {
  (void)data; (void)name;
}

static void XMLCALL on_pi(void *data, const XML_Char *target, const XML_Char *text) {
  (void)data; (void)target; (void)text;
}

static int parse_text(const char *text, int is_final) {
  XML_Parser p = XML_ParserCreate(NULL);
  if (p == NULL) return -1;
  int status = XML_Parse(p, text, (int)strlen(text), is_final);
  XML_ParserFree(p);
  return status;
}

static int rejects_name(const char *name) {
  char doc[64];
  if (snprintf(doc, sizeof doc, "<%s/>", name) <= 0) return 0;
  return parse_text(doc, 1) == XML_STATUS_ERROR;
}

static int rejects_isolated_surrogate(void) {
  const unsigned char doc[] = {0xFF, 0xFE, 0x3C, 0x00, 'a', 0x00, 0x3E, 0x00, 0x00, 0xD8};
  XML_Parser p = XML_ParserCreate("UTF-16");
  if (p == NULL) return 0;
  int status = XML_Parse(p, (const char *)doc, (int)sizeof doc, 1);
  XML_ParserFree(p);
  return status == XML_STATUS_ERROR;
}

static int parser_reset_reuses(void) {
  XML_Parser p = XML_ParserCreate(NULL);
  if (p == NULL) return 0;
  int ok = XML_Parse(p, "<a/>", 4, 1) == XML_STATUS_OK;
  XML_ParserReset(p, NULL);
  ok = ok && XML_Parse(p, "<b/>", 4, 1) == XML_STATUS_OK;
  XML_ParserFree(p);
  return ok;
}

static int rejects_overlong_parse_buffer(void) {
  XML_Parser p = XML_ParserCreate(NULL);
  if (p == NULL) return 0;
  if (XML_ParseBuffer(p, 10, 0) != XML_STATUS_ERROR) return 0;
  if (XML_GetErrorCode(p) != XML_ERROR_NO_BUFFER) return 0;
  void *buffer = XML_GetBuffer(p, 10);
  if (buffer == NULL) return 0;
  if (XML_ParseBuffer(p, 10000, 0) != XML_STATUS_ERROR) return 0;
  if (XML_GetErrorCode(p) != XML_ERROR_INVALID_ARGUMENT) return 0;
  memcpy(buffer, "<r></r>", 7);
  if (XML_ParseBuffer(p, 7, 0) != XML_STATUS_OK) return 0;
  XML_ParserFree(p);
  return 1;
}

static int rejects_billion_laughs(void) {
  char doc[2048];
  int used = snprintf(doc, sizeof doc, "<!DOCTYPE doc [<!ENTITY a0 '1234567890'>");
  for (int level = 1; level <= 7; level++) {
    used += snprintf(doc + used, sizeof doc - used, "<!ENTITY a%d '", level);
    for (int repeat = 0; repeat < 10; repeat++) used += snprintf(doc + used, sizeof doc - used, "&a%d;", level - 1);
    used += snprintf(doc + used, sizeof doc - used, "'>");
  }
  snprintf(doc + used, sizeof doc - used, "]><doc>&a7;</doc>");
  return parse_text(doc, 1) == XML_STATUS_ERROR;
}

static int XMLCALL external_entity(XML_Parser parent, const XML_Char *context, const XML_Char *base, const XML_Char *system_id, const XML_Char *public_id) {
  (void)base; (void)system_id; (void)public_id;
  XML_Parser sub = XML_ExternalEntityParserCreate(parent, context, NULL);
  if (sub == NULL) return XML_STATUS_ERROR;
  int ok = XML_Parse(sub, "", 0, 0) == XML_STATUS_OK;
  ok = ok && XML_Parse(sub, "<?target data?>", 15, 1) == XML_STATUS_OK;
  XML_ParserFree(sub);
  subparser_ok = ok;
  return ok ? XML_STATUS_OK : XML_STATUS_ERROR;
}

static int accepts_empty_nonfinal_subparser(void) {
  const char *doc = "<!DOCTYPE root [<!ENTITY ext SYSTEM 'external.dtd'>]><root>&ext;</root>";
  XML_Parser p = XML_ParserCreate(NULL);
  if (p == NULL) return 0;
  XML_SetProcessingInstructionHandler(p, on_pi);
  XML_SetExternalEntityRefHandler(p, external_entity);
  int status = XML_Parse(p, doc, (int)strlen(doc), 1);
  XML_ParserFree(p);
  return status == XML_STATUS_OK && subparser_ok;
}

int main(void) {
  const char *good = "<protocol xmlns='urn:laputa'><interface name='wl_seat'/><interface name='wl_output'/></protocol>";
  XML_Parser p = XML_ParserCreateNS(NULL, ' ');
  if (p == NULL) return 1;
  XML_SetElementHandler(p, on_start, on_end);
  if (XML_Parse(p, good, (int)strlen(good), 1) != XML_STATUS_OK) return 2;
  XML_ParserFree(p);
  if (elements != 3 || !saw_attr) return 3;

  const char *bad = "<protocol><interface></protocol>";
  p = XML_ParserCreate(NULL);
  if (XML_Parse(p, bad, (int)strlen(bad), 1) != XML_STATUS_ERROR) return 4;
  if (XML_GetErrorCode(p) != XML_ERROR_TAG_MISMATCH) return 5;
  XML_ParserFree(p);

  if (!rejects_name("\xC2\xAA") || !rejects_name("\xC2\xB5") || !rejects_name("\xC2\xBA")) return 6;
  if (parse_text("<a\xC2\xB7/>", 1) != XML_STATUS_OK) return 7;
  if (!rejects_isolated_surrogate()) return 8;
  if (!parser_reset_reuses()) return 9;
  if (!rejects_overlong_parse_buffer()) return 10;
  if (!rejects_billion_laughs()) return 11;
  if (!accepts_empty_nonfinal_subparser()) return 12;

  XML_Expat_Version v = XML_ExpatVersionInfo();
  return v.major == 2 && v.minor >= 11 ? 0 : 13;
}
""",
  )

  let binary = fp"{tmp}/proof-expat"
  run $cc fp"{tmp}/proof-expat.c" f"-I{root}/usr/include" f"-L{root}/usr/lib" "-lexpat" "-o" $binary

  env ({
    LD_LIBRARY_PATH: fp"{root}/usr/lib".display(),
  }) {
    run $binary
  }

  print "expat ok: XML 1.0r5 names, encodings, reset, parse buffer, entities and subparsers"
}
