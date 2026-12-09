#define SQLITE_CORE 1

#include "sqlite3.h"
#include "sqlite-vec.h"

int initialize_sqlite3_extensions()
{
  return sqlite3_auto_extension((void (*)(void))sqlite3_vec_init);
}
