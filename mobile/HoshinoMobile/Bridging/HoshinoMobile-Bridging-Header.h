#ifndef HOSHINO_MOBILE_BRIDGING_HEADER_H
#define HOSHINO_MOBILE_BRIDGING_HEADER_H

// Embedded Hoshino engine (engine/src/ffi.rs) — linked as libhoshino_engine.a.
// JSON-lines protocol: init once with a sink callback, then send requests with
// hoshino_core_call(); every response and event arrives at the sink.
int hoshino_core_init(const char *data_dir, void (*sink)(const char *line));
int hoshino_core_call(const char *req_json);
const char *hoshino_core_version(void);

#endif
