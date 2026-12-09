//
//  SQLiteExports.swift
//  GRDB
//
//  Created by Dmytro Maksymyak on 12.03.2026.
//

import Foundation

// Gives GRDB headers to work with, so we dont have to patch >100 files, to include SQLiteExtensions headers

#if GRDBCIPHER
@_exported import SQLCipher
#elseif GRDBFRAMEWORK
@_exported import SQLite3
#elseif GRDBCUSTOMSQLITE
@_exported import SQLiteExtensions
#elseif SQLCipher
@_exported import SQLCipher
#else
@_exported import GRDBSQLite
#endif
