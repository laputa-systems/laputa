/* Laputa EFI stub: boots the Linux kernel carried in its own .linux PE
 * section with the command line in its .cmdline section, followed by any
 * LAPUTA_NAME=value word of each SMBIOS type 11 OEM string that starts with
 * "laputa.cmdline-extra=". Other words are dropped, so an OEM string cannot
 * set root=, init=, or any other kernel parameter.
 *
 * Firmware fallback boot (EFI/BOOT/BOOTX64.EFI or BOOTAA64.EFI) passes no load options, so a
 * bare kernel sees only its built-in command line. The stub supplies the
 * line for the medium it was bundled for, and a virtual machine host can add
 * words without a QEMU -kernel/-append. The OEM strings are not
 * authenticated: Secure Boot must gate them before it is supported. */

typedef unsigned char u8;
typedef unsigned short u16;
typedef unsigned int u32;
typedef unsigned long long u64;
typedef u64 UINTN;
typedef UINTN EFI_STATUS;
typedef void *EFI_HANDLE;

#define EFI_SUCCESS 0
#define EFI_ERROR_BIT 0x8000000000000000ULL
#define EFI_LOAD_ERROR (EFI_ERROR_BIT | 1)
#define EFI_OUT_OF_RESOURCES (EFI_ERROR_BIT | 9)
#define EFI_NOT_FOUND (EFI_ERROR_BIT | 14)
#define EFI_LOADER_DATA 2

/* COMMAND_LINE_SIZE of x86 and arm64, NUL included. An x86 kernel joins its built-in
 * CONFIG_CMDLINE, a space, and these load options into one buffer of that
 * size and silently truncates the tail, so the stub keeps its own line
 * within what is left after reserving room for the built-in line. The system
 * tests hold CONFIG_CMDLINE under BUILTIN_LINE_RESERVE. */
#define KERNEL_LINE_SIZE 2048
#define BUILTIN_LINE_RESERVE 256
#define LINE_CAPACITY (KERNEL_LINE_SIZE - BUILTIN_LINE_RESERVE)

typedef struct {
  u32 data1;
  u16 data2;
  u16 data3;
  u8 data4[8];
} EFI_GUID;

typedef struct {
  u64 signature;
  u32 revision;
  u32 header_size;
  u32 crc32;
  u32 reserved;
} EFI_TABLE_HEADER;

typedef struct SIMPLE_TEXT_OUTPUT {
  void *reset;
  EFI_STATUS (*output_string)(struct SIMPLE_TEXT_OUTPUT *self, u16 *text);
} SIMPLE_TEXT_OUTPUT;

typedef struct {
  EFI_TABLE_HEADER hdr;
  void *raise_tpl, *restore_tpl;
  void *allocate_pages, *free_pages, *get_memory_map;
  EFI_STATUS (*allocate_pool)(u32 type, UINTN size, void **buffer);
  EFI_STATUS (*free_pool)(void *buffer);
  void *create_event, *set_timer, *wait_for_event, *signal_event, *close_event, *check_event;
  void *install_protocol_interface, *reinstall_protocol_interface, *uninstall_protocol_interface;
  EFI_STATUS (*handle_protocol)(EFI_HANDLE handle, EFI_GUID *protocol, void **interface);
  void *reserved, *register_protocol_notify, *locate_handle, *locate_device_path, *install_configuration_table;
  EFI_STATUS (*load_image)(u8 boot_policy, EFI_HANDLE parent, void *device_path, void *source, UINTN size, EFI_HANDLE *image);
  EFI_STATUS (*start_image)(EFI_HANDLE image, UINTN *exit_data_size, u16 **exit_data);
} EFI_BOOT_SERVICES;

typedef struct {
  EFI_GUID vendor_guid;
  void *vendor_table;
} EFI_CONFIGURATION_TABLE;

typedef struct {
  EFI_TABLE_HEADER hdr;
  u16 *firmware_vendor;
  u32 firmware_revision;
  EFI_HANDLE console_in_handle;
  void *con_in;
  EFI_HANDLE console_out_handle;
  SIMPLE_TEXT_OUTPUT *con_out;
  EFI_HANDLE standard_error_handle;
  SIMPLE_TEXT_OUTPUT *std_err;
  void *runtime_services;
  EFI_BOOT_SERVICES *boot_services;
  UINTN number_of_table_entries;
  EFI_CONFIGURATION_TABLE *configuration_table;
} EFI_SYSTEM_TABLE;

typedef struct {
  u32 revision;
  EFI_HANDLE parent_handle;
  EFI_SYSTEM_TABLE *system_table;
  EFI_HANDLE device_handle;
  void *file_path;
  void *reserved;
  u32 load_options_size;
  void *load_options;
  void *image_base;
  u64 image_size;
  u32 image_code_type;
  u32 image_data_type;
  void *unload;
} EFI_LOADED_IMAGE;

static EFI_GUID loaded_image_guid = {0x5b1b31a1, 0x9562, 0x11d2, {0x8e, 0x3f, 0x00, 0xa0, 0xc9, 0x69, 0x72, 0x3b}};
static EFI_GUID smbios_guid = {0xeb9d2d31, 0x2d88, 0x11d3, {0x9a, 0x16, 0x00, 0x90, 0x27, 0x3f, 0xc1, 0x4d}};
static EFI_GUID smbios3_guid = {0xf2fd1544, 0x9794, 0x4a2c, {0x99, 0x2e, 0xe5, 0xbb, 0xcf, 0x20, 0xe3, 0x94}};

static const char extra_prefix[] = "laputa.cmdline-extra=";

/* The compiler may emit calls to these for struct and array copies. */
void *memset(void *dest, int value, UINTN count) {
  u8 *out = dest;
  while (count--) *out++ = (u8)value;
  return dest;
}

void *memcpy(void *dest, const void *src, UINTN count) {
  u8 *out = dest;
  const u8 *in = src;
  while (count--) *out++ = *in++;
  return dest;
}

static int guid_equal(const EFI_GUID *a, const EFI_GUID *b) {
  const u8 *x = (const u8 *)a, *y = (const u8 *)b;
  for (int i = 0; i < 16; i++) if (x[i] != y[i]) return 0;
  return 1;
}

static u32 read32(const u8 *p) { return p[0] | p[1] << 8 | p[2] << 16 | (u32)p[3] << 24; }
static u16 read16(const u8 *p) { return (u16)(p[0] | p[1] << 8); }

static void say(EFI_SYSTEM_TABLE *st, const char *text) {
  u16 wide[128];
  int n = 0;
  while (text[n] && n < 125) { wide[n] = (u8)text[n]; n++; }
  wide[n++] = '\r';
  wide[n++] = '\n';
  wide[n] = 0;
  if (st->con_out) st->con_out->output_string(st->con_out, wide);
}

typedef struct {
  const u8 *data;
  UINTN size;
} Section;

/* Find a section of the loaded stub image by its 8-byte PE name. */
static Section find_section(const u8 *base, const char *name) {
  Section none = {0, 0};
  u32 pe = read32(base + 0x3c);
  if (read32(base + pe) != 0x00004550) return none;
  const u8 *coff = base + pe + 4;
  u16 count = read16(coff + 2);
  const u8 *table = coff + 20 + read16(coff + 16);
  for (u16 i = 0; i < count; i++) {
    const u8 *entry = table + i * 40;
    int match = 1;
    for (int j = 0; j < 8; j++) {
      char want = name[j];
      if (entry[j] != (u8)want) { match = 0; break; }
      if (!want) break;
    }
    if (match) {
      Section found = {base + read32(entry + 12), read32(entry + 8)};
      return found;
    }
  }
  return none;
}

/* The SMBIOS structure table: from the 64-bit entry point when the firmware
 * publishes one, else from the 32-bit one. */
static Section smbios_table(EFI_SYSTEM_TABLE *st) {
  Section none = {0, 0};
  for (UINTN i = 0; i < st->number_of_table_entries; i++) {
    EFI_CONFIGURATION_TABLE *entry = &st->configuration_table[i];
    const u8 *ep = entry->vendor_table;
    if (guid_equal(&entry->vendor_guid, &smbios3_guid) && read32(ep) == 0x334d535f) {
      Section found = {(const u8 *)(UINTN)(read32(ep + 0x10) | (u64)read32(ep + 0x14) << 32), read32(ep + 0x0c)};
      return found;
    }
  }
  for (UINTN i = 0; i < st->number_of_table_entries; i++) {
    EFI_CONFIGURATION_TABLE *entry = &st->configuration_table[i];
    const u8 *ep = entry->vendor_table;
    if (guid_equal(&entry->vendor_guid, &smbios_guid) && read32(ep) == 0x5f4d535f) {
      Section found = {(const u8 *)(UINTN)read32(ep + 0x18), read16(ep + 0x16)};
      return found;
    }
  }
  return none;
}

/* A word an OEM string may add: LAPUTA_[A-Z0-9_]+= followed by a value. */
static int accepted_word(const u8 *word, UINTN n) {
  static const char prefix[] = "LAPUTA_";
  UINTN i = 0;
  for (; i < sizeof(prefix) - 1; i++) if (i >= n || word[i] != (u8)prefix[i]) return 0;
  UINTN name_start = i;
  while (i < n && ((word[i] >= 'A' && word[i] <= 'Z') || (word[i] >= '0' && word[i] <= '9') || word[i] == '_')) i++;
  return i > name_start && i < n && word[i] == '=';
}

/* Append the accepted words of every laputa.cmdline-extra= OEM string and
 * report each dropped one. Returns the new length, or -1 when the line would
 * not fit in CAPACITY bytes with its NUL. */
static long append_extras(EFI_SYSTEM_TABLE *st, char *line, long length, long capacity) {
  Section table = smbios_table(st);
  if (!table.data) return length;
  const u8 *p = table.data, *end = table.data + table.size;
  UINTN prefix_length = sizeof(extra_prefix) - 1;
  while (p + 4 <= end) {
    u8 type = p[0], formatted = p[1];
    if (type == 127 || formatted < 4 || p + formatted > end) break;
    const u8 *strings = p + formatted, *next = strings;
    while (next + 1 < end && (next[0] || next[1])) next++;
    if (next + 1 >= end) break;
    next += 2;
    if (type == 11) {
      for (const u8 *s = strings; s < next - 1 && *s;) {
        UINTN n = 0;
        while (s + n < next && s[n]) n++;
        int match = n >= prefix_length;
        for (UINTN j = 0; match && j < prefix_length; j++) match = s[j] == (u8)extra_prefix[j];
        for (UINTN w = prefix_length; match && w < n;) {
          while (w < n && s[w] == ' ') w++;
          UINTN word_end = w;
          while (word_end < n && s[word_end] != ' ') word_end++;
          if (word_end > w) {
            if (!accepted_word(s + w, word_end - w)) {
              say(st, "laputa stub: dropped an SMBIOS word that is not LAPUTA_NAME=value");
            } else {
              if (length + 1 + (long)(word_end - w) >= capacity) return -1;
              if (length) line[length++] = ' ';
              for (UINTN j = w; j < word_end; j++) line[length++] = (char)s[j];
            }
          }
          w = word_end;
        }
        s += n + 1;
      }
    }
    p = next;
  }
  return length;
}

EFI_STATUS efi_main(EFI_HANDLE image, EFI_SYSTEM_TABLE *st) {
  EFI_BOOT_SERVICES *bs = st->boot_services;
  EFI_LOADED_IMAGE *self;
  EFI_STATUS status = bs->handle_protocol(image, &loaded_image_guid, (void **)&self);
  if (status) return status;

  Section kernel = find_section(self->image_base, ".linux");
  Section cmdline = find_section(self->image_base, ".cmdline");
  if (!kernel.data || !kernel.size) {
    say(st, "laputa stub: no .linux section");
    return EFI_NOT_FOUND;
  }

  static char line[LINE_CAPACITY];
  long length = 0;
  for (UINTN i = 0; i < cmdline.size && cmdline.data[i]; i++) {
    if (length >= (long)sizeof(line) - 1) {
      length = -1;
      break;
    }
    char c = (char)cmdline.data[i];
    line[length++] = c == '\n' ? ' ' : c;
  }
  while (length > 0 && line[length - 1] == ' ') length--;
  if (length >= 0) length = append_extras(st, line, length, sizeof(line));
  if (length < 0) {
    say(st, "laputa stub: command line too long");
    return EFI_OUT_OF_RESOURCES;
  }

  u16 *options;
  status = bs->allocate_pool(EFI_LOADER_DATA, (UINTN)(length + 1) * 2, (void **)&options);
  if (status) return status;
  for (long i = 0; i < length; i++) options[i] = (u8)line[i];
  options[length] = 0;

  EFI_HANDLE linux;
  status = bs->load_image(0, image, self->file_path, (void *)kernel.data, kernel.size, &linux);
  if (status) {
    say(st, "laputa stub: the firmware could not load the kernel");
    bs->free_pool(options);
    return status;
  }

  EFI_LOADED_IMAGE *child;
  status = bs->handle_protocol(linux, &loaded_image_guid, (void **)&child);
  if (status) {
    bs->free_pool(options);
    return status;
  }
  child->device_handle = self->device_handle;
  child->load_options = options;
  child->load_options_size = (u32)((length + 1) * 2);
  status = bs->start_image(linux, 0, 0);
  say(st, "laputa stub: the kernel returned to the firmware");
  bs->free_pool(options);
  return status;
}
