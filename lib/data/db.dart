import 'dart:async';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart';

import '../models/visit.dart';

class VisitDb {
  static final VisitDb _instance = VisitDb._();
  factory VisitDb() => _instance;
  VisitDb._();

  Database? _db;

  Future<Database> _open() async {
    if (_db != null) return _db!;
    final dir = await getApplicationDocumentsDirectory();
    final path = p.join(dir.path, 'footprint.db');
    _db = await openDatabase(
      path,
      version: 5,
      onCreate: (db, version) async {
        await db.execute('''
          CREATE TABLE visits (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            title TEXT NOT NULL,
            date TEXT NOT NULL,
            dates TEXT NOT NULL DEFAULT '',
            note TEXT NOT NULL DEFAULT '',
            lat REAL NOT NULL,
            lng REAL NOT NULL,
            coordSystem TEXT NOT NULL DEFAULT 'gcj02',
            photos TEXT NOT NULL DEFAULT '',
            category TEXT NOT NULL DEFAULT 'scenic',
            city TEXT NOT NULL DEFAULT '',
            nation TEXT NOT NULL DEFAULT '',
            address TEXT NOT NULL DEFAULT ''
          )
        ''');
      },
      onUpgrade: (db, oldVersion, newVersion) async {
        if (oldVersion < 2) {
          await db.execute(
            "ALTER TABLE visits ADD COLUMN coordSystem TEXT NOT NULL DEFAULT 'gcj02'",
          );
        }
        if (oldVersion < 3) {
          await db.execute(
            "ALTER TABLE visits ADD COLUMN category TEXT NOT NULL DEFAULT 'scenic'",
          );
          await db.execute(
            "ALTER TABLE visits ADD COLUMN city TEXT NOT NULL DEFAULT ''",
          );
          await db.execute(
            "ALTER TABLE visits ADD COLUMN nation TEXT NOT NULL DEFAULT ''",
          );
        }
        if (oldVersion < 4) {
          await db.execute(
            "ALTER TABLE visits ADD COLUMN address TEXT NOT NULL DEFAULT ''",
          );
        }
        if (oldVersion < 5) {
          await db.execute(
            "ALTER TABLE visits ADD COLUMN dates TEXT NOT NULL DEFAULT ''",
          );
        }
      },
    );
    return _db!;
  }

  Future<List<Visit>> all() async {
    final db = await _open();
    final rows = await db.query('visits', orderBy: 'date DESC, id DESC');
    return rows.map(Visit.fromMap).toList();
  }

  Future<int> insert(Visit visit) async {
    final db = await _open();
    return db.insert('visits', visit.toMap());
  }

  Future<void> update(Visit visit) async {
    if (visit.id == null) return;
    final db = await _open();
    await db.update(
      'visits',
      visit.toMap(),
      where: 'id = ?',
      whereArgs: [visit.id],
    );
  }

  Future<void> delete(int id) async {
    final db = await _open();
    await db.delete('visits', where: 'id = ?', whereArgs: [id]);
  }
}
