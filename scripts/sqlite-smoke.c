#include <stdio.h>
#include <string.h>
#include <sqlite3.h>
int main(void) {
	sqlite3 *database = NULL;
	sqlite3_stmt *statement = NULL;
	if (strcmp(sqlite3_libversion(), SQLITE_VERSION) != 0 || sqlite3_threadsafe() == 0) return 1;
	if (!sqlite3_compileoption_used("ENABLE_FTS5") ||
	    !sqlite3_compileoption_used("ENABLE_RTREE") ||
	    !sqlite3_compileoption_used("ENABLE_DBSTAT_VTAB") ||
	    !sqlite3_compileoption_used("ENABLE_COLUMN_METADATA") ||
	    !sqlite3_compileoption_used("ENABLE_STMT_SCANSTATUS") ||
	    sqlite3_compileoption_used("OMIT_LOAD_EXTENSION")) return 2;
	if (sqlite3_open(":memory:", &database) != SQLITE_OK) return 3;
	if (sqlite3_exec(database, "CREATE TABLE records(value); INSERT INTO records VALUES(42)", NULL, NULL, NULL) != SQLITE_OK) return 4;
	if (sqlite3_prepare_v2(database, "SELECT value FROM records", -1, &statement, NULL) != SQLITE_OK) return 5;
	if (sqlite3_step(statement) != SQLITE_ROW || sqlite3_column_int(statement, 0) != 42) return 6;
	sqlite3_finalize(statement);
	if (sqlite3_close(database) != SQLITE_OK) return 7;
	puts(sqlite3_libversion());
	return 0;
}
