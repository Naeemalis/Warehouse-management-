import 'package:naeemsoft_wms/data/password_security.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:sqflite/sqflite.dart';
import 'wms_database.dart';

extension WmsAccessControl on WmsDatabase {
  Future<String> companyName() async {
    final db = await database;
    final rows = await db.query('app_settings',
      columns: ['setting_value'], where: 'setting_key=?',
      whereArgs: ['company_name'], limit: 1);
    return rows.isEmpty ? '' : (rows.first['setting_value'] as String? ?? '');
  }

  Future<void> saveCompanyName(String name) async {
    final value = name.trim();
    if (value.isEmpty) throw ArgumentError('Company name is required');
    final db = await database;
    await db.insert('app_settings', {
      'setting_key': 'company_name', 'setting_value': value,
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  Future<List<Map<String, Object?>>> listDepartments({bool activeOnly = true}) async {
    final db = await database;
    return db.query('departments',
      where: activeOnly ? 'is_active=1' : null,
      orderBy: 'name COLLATE NOCASE');
  }

  Future<int> saveDepartment({int? id, required String name, String? description}) async {
    final value = name.trim();
    if (value.isEmpty) throw ArgumentError('Department name is required');
    final db = await database;
    final now = DateTime.now().toIso8601String();
    if (id == null) {
      return db.insert('departments', {
        'name': value, 'description': description?.trim(), 'created_at': now,
      });
    }
    final changed = await db.update('departments', {
      'name': value, 'description': description?.trim(),
    }, where: 'id=?', whereArgs: [id]);
    if (changed != 1) throw StateError('Department not found');
    return id;
  }

  Future<void> setDepartmentActive(int id, bool active) async {
    final db = await database;
    await db.update('departments', {'is_active': active ? 1 : 0},
      where: 'id=?', whereArgs: [id]);
  }

  Future<List<Map<String, Object?>>> listRoles({bool activeOnly = true}) async {
    final db = await database;
    return db.query('roles',
      where: activeOnly ? 'is_active=1' : null,
      orderBy: 'name COLLATE NOCASE');
  }

  Future<int> saveRole({int? id, required String name, String? description}) async {
    final value = name.trim();
    if (value.isEmpty) throw ArgumentError('Role name is required');
    final db = await database;
    final now = DateTime.now().toIso8601String();
    if (id == null) {
      return db.insert('roles', {
        'name': value, 'description': description?.trim(), 'created_at': now,
      });
    }
    final changed = await db.update('roles', {
      'name': value, 'description': description?.trim(),
    }, where: 'id=?', whereArgs: [id]);
    if (changed != 1) throw StateError('Role not found');
    return id;
  }

  Future<void> setRoleActive(int id, bool active) async {
    final db = await database;
    await db.update('roles', {'is_active': active ? 1 : 0},
      where: 'id=?', whereArgs: [id]);
  }

  Future<List<Map<String, Object?>>> listPermissions() async {
    final db = await database;
    return db.query('permissions', orderBy: 'module, permission_key');
  }

  Future<bool> roleHasPermission(int roleId, String permissionKey) async {
    final db = await database;
    final rows = await db.query('role_permissions',
      columns: ['is_allowed'],
      where: 'role_id=? AND permission_key=?',
      whereArgs: [roleId, permissionKey], limit: 1);
    return rows.isNotEmpty && rows.first['is_allowed'] == 1;
  }

  Future<void> setRolePermission({
    required int roleId, required String permissionKey, required bool allowed,
  }) async {
    final db = await database;
    final now = DateTime.now().toIso8601String();
    await db.insert('role_permissions', {
      'role_id': roleId, 'permission_key': permissionKey,
      'is_allowed': allowed ? 1 : 0, 'updated_at': now,
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  Future<void> setUserPermission({
    required int userId, required String permissionKey,
    required bool allowed, int? grantedBy,
  }) async {
    final db = await database;
    final now = DateTime.now().toIso8601String();
    await db.insert('user_permissions', {
      'user_id': userId, 'permission_key': permissionKey,
      'is_allowed': allowed ? 1 : 0, 'granted_by': grantedBy,
      'updated_at': now,
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  // A user-specific decision always overrides the role. No role name,
  // including Admin or Super Admin, bypasses an explicit permission check.
  Future<bool> userHasPermission(int userId, String permissionKey) async {
    final db = await database;
    final users = await db.query('users',
      columns: ['role_id', 'is_active'], where: 'id=?',
      whereArgs: [userId], limit: 1);
    if (users.isEmpty || users.first['is_active'] != 1) return false;
    final overrides = await db.query('user_permissions',
      columns: ['is_allowed'], where: 'user_id=? AND permission_key=?',
      whereArgs: [userId, permissionKey], limit: 1);
    if (overrides.isNotEmpty) return overrides.first['is_allowed'] == 1;
    final roleId = users.first['role_id'] as int?;
    if (roleId == null) return false;
    final grants = await db.query('role_permissions',
      columns: ['is_allowed'], where: 'role_id=? AND permission_key=?',
      whereArgs: [roleId, permissionKey], limit: 1);
    return grants.isNotEmpty && grants.first['is_allowed'] == 1;
  }


  Future<bool?> userPermissionOverride(int userId, String permissionKey) async {
    final db = await database;
    final rows = await db.query('user_permissions',
      columns: ['is_allowed'],
      where: 'user_id=? AND permission_key=?',
      whereArgs: [userId, permissionKey], limit: 1);
    if (rows.isEmpty) return null;
    return rows.first['is_allowed'] == 1;
  }

  Future<void> clearUserPermission(int userId, String permissionKey) async {
    final db = await database;
    await db.delete('user_permissions',
      where: 'user_id=? AND permission_key=?',
      whereArgs: [userId, permissionKey]);
  }

  static const FlutterSecureStorage _deviceIdentityStorage = FlutterSecureStorage();

  Future<bool> _isPairedClientDevice() async {
    final pairedHost = await _deviceIdentityStorage.read(key: 'wms_sync_host');
    final deviceToken = await _deviceIdentityStorage.read(key: 'wms_sync_device_token');
    return pairedHost != null && deviceToken != null;
  }

  Future<bool> isPrimaryAdminUser(int userId) async {
    if (await _isPairedClientDevice()) return false;
    final db = await database;
    final rows = await db.query('users',
      columns: ['is_primary_admin', 'is_active'],
      where: 'id=?', whereArgs: [userId], limit: 1);
    return rows.isNotEmpty &&
        rows.first['is_primary_admin'] == 1 &&
        rows.first['is_active'] == 1;
  }

  Future<void> _requirePrimaryAdmin(DatabaseExecutor db, int actorUserId) async {
    if (await _isPairedClientDevice()) {
      throw StateError('Paired secondary devices cannot manage user accounts; use the primary phone');
    }
    final rows = await db.rawQuery("""
      SELECT u.is_primary_admin, u.is_active
      FROM users u
      JOIN user_sessions s ON s.user_id=u.id
      WHERE u.id=? AND s.id=1
        AND s.password_hash_snapshot=u.password_hash
      LIMIT 1
    """, [actorUserId]);
    if (rows.isEmpty ||
        rows.first['is_primary_admin'] != 1 ||
        rows.first['is_active'] != 1) {
      throw StateError('Only the signed-in primary administrator on the primary phone can manage user accounts');
    }
  }

  Future<int> createUser({
    required String username,
    required String fullName,
    required String passwordHash,
    required String passwordSalt,
    int? departmentId,
    int? roleId,
    int? createdByUserId,
  }) async {
    final login = username.trim();
    final name = fullName.trim();
    if (login.isEmpty || name.isEmpty || passwordHash.isEmpty ||
        passwordSalt.isEmpty) {
      throw ArgumentError('Username, full name and password are required');
    }
    if (await _isPairedClientDevice()) {
      throw StateError('A paired secondary device cannot create the primary administrator account');
    }
    final db = await database;
    final now = DateTime.now().toIso8601String();
    return db.transaction((txn) async {
      final users = await txn.rawQuery('SELECT COUNT(*) AS total FROM users');
      final isFirstAccount = (users.first['total'] as int? ?? 0) == 0;
      if (!isFirstAccount) {
        if (createdByUserId == null) {
          throw StateError('Only the primary administrator can create users');
        }
        await _requirePrimaryAdmin(txn, createdByUserId);
      }
      return txn.insert('users', {
        'username': login,
        'full_name': name,
        'password_hash': passwordHash,
        'password_salt': passwordSalt,
        'department_id': departmentId,
        'role_id': roleId,
        'is_primary_admin': isFirstAccount ? 1 : 0,
        'created_at': now,
        'updated_at': now,
      });
    });
  }

  Future<List<Map<String, Object?>>> listUsers({bool activeOnly = true}) async {
    final db = await database;
    return db.rawQuery('''
      SELECT u.id,u.username,u.full_name,u.department_id,u.role_id,u.is_active,
        d.name AS department_name,r.name AS role_name
      FROM users u
      LEFT JOIN departments d ON d.id=u.department_id
      LEFT JOIN roles r ON r.id=u.role_id
      ${activeOnly ? 'WHERE u.is_active=1' : ''}
      ORDER BY u.full_name COLLATE NOCASE
    ''');
  }

  Future<void> updateUser({
    required int id,
    required int changedByUserId,
    required String fullName,
    int? departmentId,
    int? roleId,
    String? passwordHash,
    String? passwordSalt,
  }) async {
    if (fullName.trim().isEmpty) throw ArgumentError('Full name is required');
    final values = <String, Object?>{
      'full_name': fullName.trim(),
      'department_id': departmentId,
      'role_id': roleId,
      'updated_at': DateTime.now().toIso8601String(),
    };
    if (passwordHash != null && passwordHash.isNotEmpty) {
      if (passwordSalt == null || passwordSalt.isEmpty) {
        throw ArgumentError('Password salt is required');
      }
      values['password_hash'] = passwordHash;
      values['password_salt'] = passwordSalt;
    }
    final db = await database;
    await db.transaction((txn) async {
      await _requirePrimaryAdmin(txn, changedByUserId);
      final target = await txn.query('users',
        columns: ['is_primary_admin'],
        where: 'id=?', whereArgs: [id], limit: 1);
      if (target.isEmpty) throw StateError('User not found');
      final changed = await txn.update('users', values,
        where: 'id=?', whereArgs: [id]);
      if (changed != 1) throw StateError('User not found');
      if (passwordHash != null && passwordHash.isNotEmpty) {
        await txn.delete('user_sessions', where: 'user_id=?', whereArgs: [id]);
      }
    });
  }

  Future<Map<String, Object?>?> authenticateUser({
    required String username,
    required String password,
  }) async {
    final login = username.trim();
    if (login.isEmpty || password.isEmpty) return null;
    final db = await database;
    final rows = await db.query('users',
      where: 'username=? AND is_active=1',
      whereArgs: [login], limit: 1);
    if (rows.isEmpty) return null;
    final user = rows.first;
    final salt = user['password_salt'] as String? ?? '';
    final expected = user['password_hash'] as String? ?? '';
    if (!await PasswordSecurity.verify(
      password: password, storedHash: expected, storedSalt: salt,
    )) return null;

    // Upgrade a verified legacy SHA-256 credential transparently at login.
    var activeHash = expected;
    if (PasswordSecurity.isLegacyHash(expected)) {
      final upgraded = await PasswordSecurity.create(password);
      await db.update('users', {
        'password_hash': upgraded.hash,
        'password_salt': upgraded.salt,
        'updated_at': DateTime.now().toIso8601String(),
      }, where: 'id=?', whereArgs: [user['id']]);
      activeHash = upgraded.hash;
    }

    final now = DateTime.now().toIso8601String();
    await db.insert('user_sessions', {
      'id': 1, 'user_id': user['id'],
      'password_hash_snapshot': activeHash,
      'created_at': now, 'last_seen_at': now,
    }, conflictAlgorithm: ConflictAlgorithm.replace);
    return {
      'id': user['id'], 'username': user['username'],
      'full_name': user['full_name'], 'role_id': user['role_id'],
      'department_id': user['department_id'],
    };
  }

  Future<Map<String, Object?>?> restoreUserSession() async {
    final db = await database;
    final rows = await db.rawQuery("""
      SELECT u.id,u.username,u.full_name,u.role_id,u.department_id,
        u.password_hash,s.created_at
      FROM user_sessions s
      JOIN users u ON u.id=s.user_id
      WHERE s.id=1 AND u.is_active=1
        AND s.password_hash_snapshot=u.password_hash
      LIMIT 1
    """);
    if (rows.isEmpty) {
      await db.delete('user_sessions', where: 'id=1');
      return null;
    }
    await db.update('user_sessions',
      {'last_seen_at': DateTime.now().toIso8601String()},
      where: 'id=1');
    final user = Map<String,Object?>.from(rows.first);
    user.remove('password_hash');
    return user;
  }

  Future<void> logoutUser() async {
    final db = await database;
    await db.delete('user_sessions', where: 'id=1');
  }

  Future<bool> hasAnyUsers() async {
    final db = await database;
    final rows = await db.rawQuery('SELECT COUNT(*) AS total FROM users');
    return (rows.first['total'] as int? ?? 0) > 0;
  }

  Future<void> resetUserPassword({
    required int userId,
    required int changedByUserId,
    required String passwordHash,
    required String passwordSalt,
  }) async {
    if (passwordHash.isEmpty || passwordSalt.isEmpty) {
      throw ArgumentError('A valid password hash and salt are required');
    }
    final db = await database;
    await db.transaction((txn) async {
      await _requirePrimaryAdmin(txn, changedByUserId);
      final target = await txn.query('users',
        columns: ['is_primary_admin'],
        where: 'id=?', whereArgs: [userId], limit: 1);
      if (target.isEmpty) throw StateError('User not found');
      await txn.update('users', {
        'password_hash': passwordHash,
        'password_salt': passwordSalt,
        'updated_at': DateTime.now().toIso8601String(),
      }, where: 'id=?', whereArgs: [userId]);
      await txn.delete('user_sessions', where: 'user_id=?', whereArgs: [userId]);
    });
  }

  Future<void> setUserActive({
    required int id,
    required bool active,
    required int changedByUserId,
  }) async {
    final db = await database;
    await db.transaction((txn) async {
      await _requirePrimaryAdmin(txn, changedByUserId);
      final target = await txn.query('users',
        columns: ['is_primary_admin'],
        where: 'id=?', whereArgs: [id], limit: 1);
      if (target.isEmpty) throw StateError('User not found');
      if (target.first['is_primary_admin'] == 1) {
        throw StateError('The primary administrator cannot be disabled');
      }
      await txn.update('users', {
        'is_active': active ? 1 : 0,
        'updated_at': DateTime.now().toIso8601String(),
      }, where: 'id=?', whereArgs: [id]);
      if (!active) {
        await txn.delete('user_sessions', where: 'user_id=?', whereArgs: [id]);
      }
    });
  }

  Future<void> deleteUser({
    required int id,
    required int deletedByUserId,
  }) async {
    final db = await database;
    await db.transaction((txn) async {
      await _requirePrimaryAdmin(txn, deletedByUserId);
      final target = await txn.query('users',
        columns: ['is_primary_admin'],
        where: 'id=?', whereArgs: [id], limit: 1);
      if (target.isEmpty) throw StateError('User not found');
      if (target.first['is_primary_admin'] == 1) {
        throw StateError('The primary administrator cannot be deleted');
      }
      await txn.delete('users', where: 'id=?', whereArgs: [id]);
    });
  }
}
