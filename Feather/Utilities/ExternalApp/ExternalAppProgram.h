#ifndef FE_EXTERNAL_APP_PROGRAM_H
#define FE_EXTERNAL_APP_PROGRAM_H
#include <stdint.h>
// Inspection only: read the headers of a developer's declared iOS executable.
// Unsupported architectures, encrypted programs and malformed tables fail closed.
// Never modifies the binary or supplies any data to a decoder.
typedef enum {
    FE_EXTERNAL_PROGRAM_UNSUPPORTED,
    FE_EXTERNAL_PROGRAM_SUPPORTED,
    FE_EXTERNAL_PROGRAM_PROTECTED,
    FE_EXTERNAL_PROGRAM_READ_ERROR
} FEExternalProgramStatus;
FEExternalProgramStatus fe_external_program_status(int fd, uint64_t size, uint32_t expected_file_type);
// Legacy boolean result: only SUPPORTED is admission.
int fe_external_program(int fd, uint64_t size, uint32_t expected_file_type);
int fe_external_signature_hint(int fd, uint64_t size);
#endif
