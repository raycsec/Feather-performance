#ifndef FE_EXTERNAL_APP_PROGRAM_H
#define FE_EXTERNAL_APP_PROGRAM_H
#include <stdint.h>
// Inspection only: read the headers of a developer's declared iOS executable.
// Unsupported architectures, encrypted programs and malformed tables fail closed.
// Never modifies the binary or supplies any data to a decoder.
int fe_external_program(int fd, uint64_t size, uint32_t expected_file_type);
int fe_external_signature_hint(int fd, uint64_t size);
#endif
