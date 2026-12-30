// Fixture driver: links the actual resource reader and plist emitter only. Never signs an executable.
#include "bundle.h"
#include <chrono>
#include <sys/resource.h>

static string hex(const string& s) {
    static const char* digits = "0123456789abcdef";
    string out;
    for (unsigned char c : s) { out += digits[c / 16]; out += digits[c % 16]; }
    return out;
}

int main(int argc, char** argv) {
    if (argc != 3) return 2;
    const string mode = argv[1], path = argv[2];
    if (mode == "manifest" || mode == "nested" || mode == "largeManifest" || mode == "cancelManifest") {
        ZBundle bundle; bundle.m_strAppFolder = mode == "nested" ? "/" : path;
        jvalue manifest;
#ifndef BASELINE
        int64_t previous = -1, denominator = -1;
        bool finished = false, cancel = false;
        unsigned intermediate = 0;
        bundle.mainResourceProgress = [&](bool end, int64_t n, int64_t total) {
            if (mode == "nested" || finished || n < previous || n > total ||
                (denominator != -1 && total != denominator) || (previous == -1 && n != 0) ||
                (end && n != total)) abort();
            if (!end && n > 0 && n < total) ++intermediate;
            previous = n; denominator = total; finished = end;
            if (mode == "cancelManifest") cancel = true;
        };
        bundle.resourceCancelled = [&]{ return cancel; };
#endif
        if (!bundle.GenerateCodeResources(path, manifest)) return 1;
#ifndef BASELINE
        if (mode != "nested" && !finished) abort();
        if (mode == "largeManifest") {
            if (!intermediate || denominator <= INT64_C(4294967296)) abort();
            fprintf(stderr, "intermediate-updates %u\n", intermediate);
        }
        fprintf(stderr, "root-bytes %lld\n", (long long)denominator);
#endif
        string output; manifest.style_write_plist(output); fputs(output.c_str(), stdout); return 0;
    }
    // The caller-owned outputs must not survive either a failed read or cancellation.
    string a = "stale", b = "stale";
    uint64_t n = 0, blocks = 0;
    auto start = std::chrono::steady_clock::now();
#ifdef BASELINE
    bool ok = ZSHA::SHAFile(path.c_str(), a, b);
#else
    auto step = [&](size_t chunk) {
        if (chunk > 64 * 1024) abort();
        if (chunk) { ++blocks; n += chunk; }
        if (mode == "truncate" && blocks == 1 && truncate(path.c_str(), 0) != 0) abort();
        return mode != "cancel" || !chunk;
    };
    bool ok = mode == "base64" ? ZSHA::SHABase64File(path.c_str(), a, b, step) :
                                 ZSHA::SHAFile(path.c_str(), a, b, step);
#endif
    if (!ok) return a.empty() && b.empty() ? 1 : 3;
    auto seconds = std::chrono::duration<double>(std::chrono::steady_clock::now() - start).count();
    struct rusage ru; if (getrusage(RUSAGE_SELF, &ru)) return 2;
    long rss = ru.ru_maxrss;
#ifdef __APPLE__
    rss /= 1024;
#endif
    printf("%s %s %llu %llu %.6f %ld\n", (mode == "base64" ? a : hex(a)).c_str(),
           (mode == "base64" ? b : hex(b)).c_str(), (unsigned long long)n,
           (unsigned long long)blocks, seconds, rss);
}
