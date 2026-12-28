// SPDX-License-Identifier: LicenseRef-MITNC-1.0

#ifndef KITH_SQLITE_VEC_H
#define KITH_SQLITE_VEC_H

#ifdef __cplusplus
extern "C" {
#endif

/// Initializes `sqlite-vec` directly on an opened `sqlite3 *` connection handle.
/// Invoked per-connection from GRDB's `Configuration.prepareDatabase` (Apple platforms
/// intentionally deprecate and disable process-global `sqlite3_auto_extension`).
/// Returns SQLITE_OK (0) on success or a SQLite error code on failure.
int kith_init_sqlite_vec_connection(void *raw_db);

#ifdef __cplusplus
}
#endif

#endif /* KITH_SQLITE_VEC_H */
