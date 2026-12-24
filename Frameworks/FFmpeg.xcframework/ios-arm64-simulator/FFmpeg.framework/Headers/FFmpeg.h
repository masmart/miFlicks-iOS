#ifndef FFTOOLS_EMBED_H
#define FFTOOLS_EMBED_H

#include <stdint.h>

/** Receives one piece of log text. Any thread may call it. */
typedef void (*ffmpeg_embed_log)(void *context, const char *text);

/** Receives the position in the output in microseconds, or -1 when it is not known.
 *  Return nonzero to stop the run. Any thread may call it. */
typedef int (*ffmpeg_embed_poll)(void *context, int64_t time);

/** Runs the ffmpeg program with these arguments and returns its exit code, 0 for success.
 *  The program keeps its state in globals, so allow only one run at a time. */
__attribute__((visibility("default")))
int ffmpeg_embed_run(int argc, char **argv, void *context, ffmpeg_embed_log log, ffmpeg_embed_poll poll);

#endif
