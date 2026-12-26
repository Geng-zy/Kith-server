// SPDX-License-Identifier: LicenseRef-MITNC-1.0

#include "kith_sqlite_vec.h"
#include "sqlite-vec.h"

#include <sqlite3.h>
#include <stddef.h>

#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wshorten-64-to-32"
#pragma clang diagnostic ignored "-Wpointer-sign"
#include "vendor/sqlite-vec.c"
#pragma clang diagnostic pop

int kith_init_sqlite_vec_connection(void *raw_db) {
    if (raw_db == NULL) {
        return SQLITE_MISUSE;
    }
    char *err_msg = NULL;
    int rc = sqlite3_vec_init((sqlite3 *)raw_db, &err_msg, NULL);
    if (err_msg != NULL) {
        sqlite3_free(err_msg);
    }
    return rc;
}
