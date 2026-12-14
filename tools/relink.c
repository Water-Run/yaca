/*
Author: WaterRun
Date: 2026-12-14
File: relink.c
Description: Reconstruct shared LuaInstaller materials on explicit Windows export only. Included after the generated payload descriptors.
*/

#ifdef YACA_PACKED_EXPORT
#include <zlib.h>

#ifdef YACA_BOOT_COUNT
/* Reproduce the exact launcher initializer from the program's existing compressed bootstrap.
 * @param out unsigned_char* Start of the omitted hexadecimal lines in a private export buffer.
 * @param size size_t Capacity of the omitted region in bytes.
 * @return int result Nonzero for an exact fit, zero for a mismatched generator layout.
 * @effect Writes uppercase byte literals, indentation and LF line endings without using the locale.
 */
static int yaca_boot_lines(unsigned char *out, size_t size)
{
    static const char digits[] = "0123456789ABCDEF";
    if (size != 6u * YACA_BOOT_COUNT + 4u * ((YACA_BOOT_COUNT + 11u) / 12u)) return 0;
    for (size_t i = 0; i < YACA_BOOT_COUNT; ++i) {
        unsigned char b = luai_bootstrap[i];
        if (!(i % 12)) { memset(out, ' ', 4); out += 4; }
        *out++ = '0';
        *out++ = 'x';
        *out++ = digits[b >> 4];
        *out++ = digits[b & 15];
        *out++ = ',';
        *out++ = (i % 12 == 11 || i + 1 == YACA_BOOT_COUNT) ? '\n' : ' ';
    }
    return 1;
}
#endif

/* Recover windres section contents using the resource directory of this mapped PE32 image.
 * @param out unsigned_char* Complete object with the COFF header and relocation table already in place.
 * @param size size_t Original length of the resource object.
 * @param length size_t Section byte count certified against the preliminary link.
 * @return int result Nonzero for a valid section, zero for invalid bounds or an unsupported relocation.
 * @effect Copies resource bytes and restores each i386 DIR32NB addend in the private export buffer.
 */
static int yaca_resource_object(unsigned char *out, size_t size, size_t length)
{
    const unsigned char *base = (const unsigned char *)GetModuleHandleW(NULL);
    if (!base || size < 60 || length < 4 || length > size - 60) return 0;
    const IMAGE_DOS_HEADER *dos = (const IMAGE_DOS_HEADER *)base;
    if (dos->e_magic != IMAGE_DOS_SIGNATURE || dos->e_lfanew < 0) return 0;
    const IMAGE_NT_HEADERS32 *nt = (const IMAGE_NT_HEADERS32 *)(base + dos->e_lfanew);
    if (nt->Signature != IMAGE_NT_SIGNATURE || nt->OptionalHeader.Magic != IMAGE_NT_OPTIONAL_HDR32_MAGIC ||
        nt->OptionalHeader.NumberOfRvaAndSizes <= IMAGE_DIRECTORY_ENTRY_RESOURCE) return 0;
    IMAGE_DATA_DIRECTORY r = nt->OptionalHeader.DataDirectory[IMAGE_DIRECTORY_ENTRY_RESOURCE];
    if (!r.VirtualAddress || r.Size < length || r.VirtualAddress >= nt->OptionalHeader.SizeOfImage ||
        length > nt->OptionalHeader.SizeOfImage - r.VirtualAddress) return 0;
    WORD count;
    memcpy(&count, out + 52, sizeof(count));
    if (count > (size - length - 60) / 10) return 0;
    memcpy(out + 60, base + r.VirtualAddress, length);
    for (size_t i = 0; i < count; ++i) {
        const unsigned char *entry = out + 60 + length + 10 * i;
        DWORD pos, value;
        memcpy(&pos, entry, 4);
        if (pos > length - 4 || entry[8] != 7 || entry[9]) return 0;
        memcpy(&value, out + 60 + pos, 4);
        if (value < r.VirtualAddress) return 0;
        value -= r.VirtualAddress;
        memcpy(out + 60 + pos, &value, 4);
    }
    return 1;
}

/* Inflate one export template and reconstruct its shared span, if any.
 * @param index size_t Index of the original file in the payload.
 * @param out unsigned_char* Caller-owned buffer of the exact expanded file length.
 * @return int result Nonzero if the restored file matches the original CRC, zero on any failure.
 * @effect Writes only the private output buffer and leaves the mapped image unmodified.
 */
static int yaca_restore_export(size_t index, unsigned char *out)
{
    const unsigned long *meta = yaca_exports[index];
    size_t size = luai_files[index].size, start = meta[2], length = meta[3];
    if (start > size || length > size - start) return 0;
    unsigned long raw = (unsigned long)(size - length);
    if (uncompress(out, &raw, luai_files[index].data, meta[0]) != Z_OK || raw != size - length) return 0;
    if (length) {
        memmove(out + start + length, out + start, raw - start);
        if (meta[1] == 2 && start == 60) {
            if (!yaca_resource_object(out, size, length)) return 0;
#ifdef YACA_BOOT_COUNT
        } else if (meta[1] == 1) {
            if (!yaca_boot_lines(out + start, length)) return 0;
#endif
        } else return 0;
    }
    return crc32(0, out, (uInt)size) == meta[4];
}
#endif
