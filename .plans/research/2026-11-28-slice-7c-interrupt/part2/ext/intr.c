/* Spike 7c: a deterministic interrupt for probes. Loaded into a connection
 * by load-extension!, it installs a SQLITE_TRACE_STMT callback; once armed
 * with a prefix, the next statement (after SKIP others) whose SQL starts
 * with that prefix is interrupted as it starts: the callback runs inside the
 * step, after SQLite has cleared the flag (chez-sqlite3's traps). Also a SQL
 * function spike_interrupt() that interrupts its own connection mid-statement,
 * and spike_busy(), the count of statements of the connection that are busy.
 * Chez reaches spike_arm / spike_fired / spike_busy by load-shared-object. */
#include <string.h>
#include <stdio.h>
#include <sqlite3ext.h>
SQLITE_EXTENSION_INIT1

static sqlite3 *g_db = 0;
static char g_prefix[128];
static volatile int g_armed = 0, g_skip = 0, g_fired = 0, g_log = 0;

#include <time.h>
static char g_watch[128];
static volatile long long g_watch_us = 0;
long long spike_now_us(void) { struct timespec ts; clock_gettime(CLOCK_MONOTONIC, &ts); return ts.tv_sec * 1000000LL + ts.tv_nsec / 1000; }
void spike_watch(const char *prefix) { strncpy(g_watch, prefix, sizeof g_watch - 1); g_watch[sizeof g_watch - 1] = 0; g_watch_us = 0; }
long long spike_watch_us(void) { return g_watch_us; }
static int trace_cb(unsigned t, void *ctx, void *p, void *x) {
  if (t == SQLITE_TRACE_STMT) {
    const char *sql = (const char *)x;
    if (g_watch[0] && g_watch_us == 0 && sql && strncmp(sql, g_watch, strlen(g_watch)) == 0) g_watch_us = spike_now_us();
    if (g_log && sql) { fprintf(stderr, "  [trace] %.200s\n", sql); }
    if (g_armed && sql && strncmp(sql, g_prefix, strlen(g_prefix)) == 0) {
      if (g_skip > 0) { g_skip--; }
      else { g_armed = 0; g_fired++; sqlite3_interrupt((sqlite3 *)ctx); }
    }
  }
  return 0;
}

static void fn_interrupt(sqlite3_context *ctx, int n, sqlite3_value **v) {
  g_fired++;
  sqlite3_interrupt(sqlite3_context_db_handle(ctx));
  sqlite3_result_int(ctx, 1);
}

void spike_arm(const char *prefix, int skip) {
  strncpy(g_prefix, prefix, sizeof g_prefix - 1); g_prefix[sizeof g_prefix - 1] = 0;
  g_skip = skip; g_armed = 1;
}
void spike_disarm(void) { g_armed = 0; }
void spike_log(int on) { g_log = on; }
int spike_fired(void) { return g_fired; }
int spike_armed(void) { return g_armed; }
int spike_busy(void) {
  int n = 0; sqlite3_stmt *s = 0;
  if (!g_db) return -1;
  while ((s = sqlite3_next_stmt(g_db, s)) != 0) if (sqlite3_stmt_busy(s)) n++;
  return n;
}
int spike_is_interrupted(void) {
#if SQLITE_VERSION_NUMBER >= 3041000
  return g_db ? sqlite3_is_interrupted(g_db) : -1;
#else
  return -1;
#endif
}

#ifdef _WIN32
__declspec(dllexport)
#endif
int sqlite3_intr_init(sqlite3 *db, char **err, const sqlite3_api_routines *api) {
  SQLITE_EXTENSION_INIT2(api);
  g_db = db;
  sqlite3_trace_v2(db, SQLITE_TRACE_STMT, trace_cb, db);
  sqlite3_create_function(db, "spike_interrupt", 0, SQLITE_UTF8, 0, fn_interrupt, 0, 0);
  return SQLITE_OK;
}
