import 'dart:convert';
import 'dart:math' as math;
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';

import '../../theme/app_theme.dart';
import '../../widgets/admin_header.dart';
import 'admin_sidebar.dart';

// ─────────────────────────── KONSTANTA ───────────────────────────

const _navy = AppPalette.navy;
const _blue = AppPalette.blue;
const _bg = AppPalette.background;
const _sideWidth = 360.0;
const int _maxActiveTasks = 5;

const _months = [
  'Januari',
  'Februari',
  'Maret',
  'April',
  'Mei',
  'Juni',
  'Juli',
  'Agustus',
  'September',
  'Oktober',
  'November',
  'Desember',
];

const _shortMonths = [
  'Jan',
  'Feb',
  'Mar',
  'Apr',
  'Mei',
  'Jun',
  'Jul',
  'Agu',
  'Sep',
  'Okt',
  'Nov',
  'Des',
];

// ─────────────────────────── HELPER ───────────────────────────

String _taskStatus(dynamic value) {
  switch ((value ?? 'pending').toString().toLowerCase()) {
    case 'berlangsung':
      return 'Berlangsung';
    case 'dikumpulkan':
      return 'Dikumpulkan';
    case 'revisi':
      return 'Revisi';
    case 'terkendala':
      return 'Terkendala';
    case 'disetujui':
    case 'selesai':
      return 'Selesai';
    case 'antrean':
    case 'menunggu giliran':
      return 'Antrean';
    default:
      return 'Pending';
  }
}

String _priorityOf(Map<String, dynamic> a, Map<String, dynamic>? task) {
  final p =
      (a['prioritas'] ??
              a['priority'] ??
              task?['prioritas'] ??
              task?['priority'] ??
              'sedang')
          .toString()
          .toLowerCase();

  if (p.contains('tinggi') || p == 'high') return 'Tinggi';
  if (p.contains('rendah') || p == 'low') return 'Rendah';
  return 'Sedang';
}

DateTime? _parseDate(dynamic v) {
  if (v is Timestamp) return v.toDate();
  if (v is DateTime) return v;
  if (v is String && v.isNotEmpty) return DateTime.tryParse(v);
  return null;
}

String _fmtDate(DateTime? d) =>
    d == null ? '-' : '${d.day} ${_shortMonths[d.month - 1]} ${d.year}';


bool _givenIn(Map<String, dynamic> t, int month, int year) {
  final d = t['mulai'] as DateTime?;
  return d != null && d.month == month && d.year == year;
}

bool _overlapsMonth(Map<String, dynamic> t, int month, int year) {
  final start = t['mulai'] as DateTime?;
  final end = (t['selesai'] as DateTime?) ?? start;

  if (start == null || end == null) return false;

  final monthStart = DateTime(year, month, 1);
  final monthEnd = DateTime(year, month + 1, 1);

  final s = DateTime(start.year, start.month, start.day);
  final e = DateTime(end.year, end.month, end.day);

  final lo = s.isBefore(e) ? s : e;
  final hi = s.isBefore(e) ? e : s;

  return lo.isBefore(monthEnd) && !hi.isBefore(monthStart);
}

// HANYA tugas Berlangsung yang dihitung sebagai tugas aktif.
bool _isActive(Map<String, dynamic> t) => t['status'] == 'Berlangsung';

// Status sibuk jika tugas Berlangsung mencapai minimal 5.
bool _isBusy(List<Map<String, dynamic>> tasks) =>
    tasks.where(_isActive).length >= _maxActiveTasks;

bool _coversDay(Map<String, dynamic> t, DateTime day) {
  final start = t['mulai'] as DateTime?;
  final end = (t['selesai'] as DateTime?) ?? start;

  if (start == null || end == null) return false;

  final s = DateTime(start.year, start.month, start.day);
  final e = DateTime(end.year, end.month, end.day);
  final d = DateTime(day.year, day.month, day.day);

  final lo = s.isBefore(e) ? s : e;
  final hi = s.isBefore(e) ? e : s;

  return !d.isBefore(lo) && !d.isAfter(hi);
}

/// Apakah sebuah tugas mencakup tanggal [day]
/// (tanggal mulai s/d tanggal selesai, inklusif).
/// Tugas satu hari (mulai = selesai) hanya mencakup hari itu saja.
bool _coversDay(Map<String, dynamic> t, DateTime day) {
  final start = t['mulai'] as DateTime?;
  final end = (t['selesai'] as DateTime?) ?? start;
  if (start == null || end == null) return false;
  final s = DateTime(start.year, start.month, start.day);
  final e = DateTime(end.year, end.month, end.day);
  final d = DateTime(day.year, day.month, day.day);
  final lo = s.isBefore(e) ? s : e;
  final hi = s.isBefore(e) ? e : s;
  return !d.isBefore(lo) && !d.isAfter(hi);
}

/// Staff dianggap sibuk pada [day] bila ada tugas belum selesai
/// yang rentang tanggalnya mencakup hari tersebut (kapasitas 1 tugas/hari).
bool _busyOn(List<Map<String, dynamic>> tasks, DateTime day) =>
    tasks.any((t) => _isActive(t) && _coversDay(t, day));

Color _prioColor(String p) {
  if (p == 'Tinggi') return Colors.red.shade600;
  if (p == 'Rendah') return Colors.green.shade600;
  return Colors.amber.shade700;
}

Color _statusColor(String s) {
  switch (s) {
    case 'Berlangsung':
      return AppTaskStatus.color('berlangsung');
    case 'Dikumpulkan':
      return AppTaskStatus.color('dikumpulkan');
    case 'Revisi':
      return AppTaskStatus.color('revisi');
    case 'Terkendala':
      return AppTaskStatus.color('terkendala');
    case 'Selesai':
      return AppTaskStatus.color('disetujui');
    case 'Antrean':
      return Colors.blueGrey.shade600;
    default:
      return Colors.blueGrey.shade500;
  }
}

Widget _pill(String text, Color color, {IconData? icon}) => Container(
  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
  decoration: BoxDecoration(
    color: color.withOpacity(.12),
    borderRadius: BorderRadius.circular(20),
  ),
  child: Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      if (icon != null) ...[
        Icon(icon, size: 12, color: color),
        const SizedBox(width: 4),
      ],
      Text(
        text,
        style: TextStyle(
          color: color,
          fontSize: AppTypography.caption,
          fontWeight: FontWeight.w700,
        ),
      ),
    ],
  ),
);

Widget _workBadge(String status) => status == 'Sibuk'
    ? _pill('Sibuk', Colors.orange.shade800, icon: Icons.work_rounded)
    : _pill('Tersedia', Colors.green.shade700, icon: Icons.check_circle);

Widget _avatar(Map<String, dynamic> s, double radius) {
  final b = (s['foto_base64'] ?? '').toString();
  ImageProvider? image;

  if (b.isNotEmpty) {
    try {
      image = MemoryImage(base64Decode(b));
    } catch (_) {}
  }

  return CircleAvatar(
    radius: radius,
    backgroundColor: const Color(0xFFEAF3FC),
    backgroundImage: image,
    child: image == null
        ? Icon(Icons.person, color: _blue, size: radius + 4)
        : null,
  );
}

BoxDecoration _card([double r = 16]) => BoxDecoration(
  color: Colors.white,
  borderRadius: BorderRadius.circular(r),
  boxShadow: [
    BoxShadow(
      color: _navy.withOpacity(.05),
      blurRadius: 14,
      offset: const Offset(0, 4),
    ),
  ],
);

// ─────────────────────────── HALAMAN STATUS STAFF ───────────────────────────

class StatusStaffPage extends StatefulWidget {
  const StatusStaffPage({super.key});

  @override
  State<StatusStaffPage> createState() => _StatusStaffPageState();
}

class _StatusStaffPageState extends State<StatusStaffPage>
    with AutomaticKeepAliveClientMixin {
  static const _perPage = 10;

  final db = FirebaseFirestore.instance;
  final search = TextEditingController();

  String query = '';
  String filter = 'Semua';
  int page = 0;

  late Future<List<Map<String, dynamic>>> _assignFuture;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _assignFuture = _loadAssignments();
  }

  @override
  void dispose() {
    search.dispose();
    super.dispose();
  }

  Future<List<Map<String, dynamic>>> _loadAssignments() async {
    final snaps = await Future.wait([
      db.collection('penugasan').get(),
      db.collection('tugas').get(),
    ]);

    final tugas = {for (final d in snaps[1].docs) d.id: d.data()};

    final out = <Map<String, dynamic>>[];

    for (final doc in snaps[0].docs) {
      final a = doc.data();
      final task = tugas[(a['tugas_id'] ?? '').toString()];

      final tenggat = _parseDate(
        task?['tanggal_selesai_tugas'] ?? a['deadline'] ?? a['tenggat'],
      );

      final diberikan =
          _parseDate(
            task?['tanggal_mulai_tugas'] ??
                task?['tanggal_tugas_diberikan'] ??
                a['created_at'] ??
                a['tanggal_diberikan'],
          ) ??
          tenggat;

      out.add({
        'id': doc.id,
        'uid':
            (a['staff_uid'] ??
                    a['staff_id'] ??
                    a['uid_staff'] ??
                    a['user_id'] ??
                    '')
                .toString(),
        'nama': (a['staff_nama'] ?? a['nama_staff'] ?? '')
            .toString()
            .trim()
            .toLowerCase(),
        'nip': (a['staff_nip'] ?? a['nip_staff'] ?? '').toString(),
        'judul':
            (task?['judul'] ??
                    a['judul'] ??
                    a['tugas_judul'] ??
                    'Tugas tanpa judul')
                .toString(),
        'status': _taskStatus(a['status']),
        'prioritas': _priorityOf(a, task),
        'mulai': diberikan,
        'selesai': tenggat,
        'deadline': tenggat ?? diberikan,
      });
    }

    return out;
  }

  List<Map<String, dynamic>> _tasksFor(
    Map<String, dynamic> staff,
    String uid,
    List<Map<String, dynamic>> assignments,
  ) {
    final name = (staff['nama'] ?? '').toString().trim().toLowerCase();
    final nip = (staff['nip'] ?? '').toString();

    return assignments.where((a) {
      final byUid = (a['uid'] as String).isNotEmpty && a['uid'] == uid;
      final byName = name.isNotEmpty && a['nama'] == name;
      final byNip = nip.isNotEmpty && a['nip'] == nip;

      return byUid || byName || byNip;
    }).toList();
  }

  List<Map<String, dynamic>> _buildRows(
    List<QueryDocumentSnapshot<Map<String, dynamic>>> docs,
    List<Map<String, dynamic>> assignments,
  ) {
    final rows = <Map<String, dynamic>>[];

    final today = DateTime.now();

    for (final doc in docs) {
      final staff = doc.data();
      final role = (staff['role'] ?? 'staff').toString().toLowerCase();

      if (role == 'admin' || role == 'atasan') continue;

      final tasks = _tasksFor(staff, doc.id, assignments);

      // Hanya status BERLANGSUNG yang masuk daftar aktif.
      final active = tasks.where(_isActive).toList()
        ..sort((a, b) {
          final da = a['deadline'] as DateTime?;
          final db = b['deadline'] as DateTime?;

          if (da == null && db == null) return 0;
          if (da == null) return 1;
          if (db == null) return -1;

          return da.compareTo(db);
        });

      rows.add({
        'id': doc.id,
        'staff': staff,
        'tasks': tasks,
        'active': active,
        'current': active.isEmpty ? null : active.first,


        // 0-4 aktif = Tersedia, 5 atau lebih = Sibuk.
        'status': active.length >= _maxActiveTasks ? 'Sibuk' : 'Tersedia',

        // Sibuk bila hari ini ada tugas belum selesai yang rentangnya
        // mencakup hari ini (kapasitas 1 tugas per hari).
        'status': _busyOn(tasks, today) ? 'Sibuk' : 'Tersedia',

      });
    }

    return rows;
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);

    final wide = MediaQuery.of(context).size.width >= 900;

    return Scaffold(
      backgroundColor: _bg,
      drawer: wide ? null : const AdminSidebar(currentIndex: 3, isDrawer: true),
      body: Row(
        children: [
          if (wide) const AdminSidebar(currentIndex: 3),
          Expanded(
            child: Column(
              children: [
                AdminHeader(title: 'Status Karyawan', showSidebar: wide),
                Expanded(
                  child: StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
                    stream: db.collection('users').snapshots(),
                    builder: (context, snap) {
                      if (snap.hasError) {
                        return _message('Gagal memuat staff: ${snap.error}');
                      }

                      if (!snap.hasData) {
                        return const Center(child: CircularProgressIndicator());
                      }

                      return FutureBuilder<List<Map<String, dynamic>>>(
                        future: _assignFuture,
                        builder: (context, aSnap) {
                          if (aSnap.hasError) {
                            return _message(
                              'Gagal memuat penugasan: ${aSnap.error}',
                            );
                          }

                          if (!aSnap.hasData) {
                            return const Center(
                              child: CircularProgressIndicator(),
                            );
                          }

                          final all = _buildRows(snap.data!.docs, aSnap.data!);

                          return _content(all, wide);
                        },
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _content(List<Map<String, dynamic>> all, bool wide) {
    final q = query.toLowerCase().trim();

    final filtered = all.where((r) {
      final s = r['staff'] as Map<String, dynamic>;

      bool has(String k) => (s[k] ?? '').toString().toLowerCase().contains(q);

      final matches = q.isEmpty || has('nama') || has('nip') || has('jabatan');

      return matches && (filter == 'Semua' || r['status'] == filter);
    }).toList();

    final pages = math.max(1, (filtered.length / _perPage).ceil());
    final pg = page.clamp(0, pages - 1);

    final shown = filtered.skip(pg * _perPage).take(_perPage).toList();

    return LayoutBuilder(
      builder: (context, c) {
        final twoCol = c.maxWidth >= 1100;

        final main = Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _summary(all, compact: !wide),
            SizedBox(height: wide ? 16 : 12),
            _toolbar(wide),
            const SizedBox(height: 14),
            if (shown.isEmpty)
              _empty()
            else if (wide)
              _tableCard(shown, pg, pages)
            else
              Column(children: [_mobileList(shown), _pager(pg, pages)]),
          ],
        );

        final side = Column(
          children: [
            _workloadCard(all),
            const SizedBox(height: 16),
            _statusInfoCard(),
          ],
        );

        return SingleChildScrollView(
          padding: EdgeInsets.all(wide ? 24 : 16),
          child: !wide
              ? Column(children: [main, const SizedBox(height: 16), side])
              : twoCol
              ? Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(child: main),
                    const SizedBox(width: 20),
                    SizedBox(width: _sideWidth, child: side),
                  ],
                )
              : Column(children: [main, const SizedBox(height: 16), side]),
        );
      },
    );
  }

  Widget _toolbar(bool wide) {
    final searchField = Container(
      height: 48,
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(.05),
            blurRadius: 10,
            offset: const Offset(0, 3),
          ),
        ],
      ),
      child: TextField(
        controller: search,
        onChanged: (v) => setState(() {
          query = v;
          page = 0;
        }),
        textInputAction: TextInputAction.search,
        decoration: InputDecoration(
          hintText: 'Cari nama, jabatan, atau NIP...',
          hintStyle: TextStyle(
            color: Colors.grey.shade500,
            fontSize: AppTypography.body,
          ),
          prefixIcon: const Icon(Icons.search_rounded, color: _blue),
          suffixIcon: query.isEmpty
              ? null
              : IconButton(
                  icon: const Icon(Icons.close_rounded, size: 20),
                  onPressed: () {
                    search.clear();
                    setState(() {
                      query = '';
                      page = 0;
                    });
                  },
                ),
          border: InputBorder.none,
          contentPadding: const EdgeInsets.symmetric(vertical: 14),
        ),
      ),
    );

    final segmented = Container(
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(.05),
            blurRadius: 10,
            offset: const Offset(0, 3),
          ),
        ],
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: ['Semua', 'Tersedia', 'Sibuk'].map((f) {
          final sel = filter == f;

          return InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap: () => setState(() {
              filter = f;
              page = 0;
            }),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 9),
              decoration: BoxDecoration(
                color: sel ? _blue : Colors.transparent,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Text(
                f,
                style: TextStyle(
                  color: sel ? Colors.white : _navy,
                  fontWeight: FontWeight.w600,
                  fontSize: AppTypography.small,
                ),
              ),
            ),
          );
        }).toList(),
      ),
    );

    if (wide) {
      return Row(
        children: [
          Expanded(child: searchField),
          const SizedBox(width: 12),
          segmented,
        ],
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [searchField, const SizedBox(height: 10), segmented],
    );
  }

  Widget _summary(List<Map<String, dynamic>> rows, {bool compact = false}) {
    final total = rows.length;
    final busy = rows.where((r) => r['status'] == 'Sibuk').length;
    final available = total - busy;

    Widget statCard(String label, int value, IconData icon, Color color) {
      return Container(
        padding: const EdgeInsets.fromLTRB(12, 12, 12, 10),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(16),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withOpacity(.04),
              blurRadius: 8,
              offset: const Offset(0, 2),
            ),
          ],
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: color.withOpacity(.12),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Icon(icon, size: 18, color: color),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerLeft,
                    child: Text(
                      '$value',
                      style: TextStyle(
                        fontSize: AppTypography.section,
                        fontWeight: FontWeight.bold,
                        color: color,
                      ),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              label,
              maxLines: 2,
              softWrap: true,
              style: TextStyle(
                fontSize: AppTypography.caption,
                height: 1.2,
                fontWeight: FontWeight.w500,
                color: Colors.grey.shade700,
              ),
            ),
          ],
        ),
      );
    }

    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: statCard('Total Staff', total, Icons.groups_rounded, _blue),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: statCard(
              'Tersedia',
              available,
              Icons.check_circle_rounded,
              Colors.green.shade700,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: statCard(
              'Sibuk',
              busy,
              Icons.work_rounded,
              Colors.orange.shade800,
            ),
          ),
        ],
      ),
    );
  }

  Widget _tableCard(List<Map<String, dynamic>> rows, int pg, int pages) {
    Widget head(String t, int flex) => Expanded(
      flex: flex,
      child: Text(
        t,
        style: TextStyle(
          fontSize: AppTypography.caption,
          fontWeight: FontWeight.w700,
          color: Colors.grey.shade600,
        ),
      ),
    );

    return Container(
      decoration: _card(),
      child: Column(
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
            decoration: const BoxDecoration(
              color: Color(0xFFF1F5F9),
              borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
            ),
            child: Row(
              children: [
                head('Nama Karyawan', 22),
                head('Total Tugas', 16),
                head('Aktif', 12),
                head('Tinggi', 12),
                head('Sedang', 12),
                head('Rendah', 12),
                head('Status Karyawan', 18),
                head('Detail', 12),
              ],
            ),
          ),
          for (final r in rows) _tableRow(r),
          _pager(pg, pages),
        ],
      ),
    );
  }

  Widget _tableRow(Map<String, dynamic> r) {
    final s = r['staff'] as Map<String, dynamic>;
    final ts = r['tasks'] as List<Map<String, dynamic>>;
    final now = DateTime.now();


    // Total tugas bulan ini dihitung dari tugas yang DIBERIKAN pada bulan ini.

    final currentMonthTasks = ts
        .where((t) => _givenIn(t, now.month, now.year))
        .length;

    int count(String p) => ts
        .where((t) => t['prioritas'] == p && _givenIn(t, now.month, now.year))
        .length;

    final activeCount = (r['active'] as List).length;

    return InkWell(
      onTap: () => _detail(r),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
        decoration: BoxDecoration(
          border: Border(top: BorderSide(color: Colors.grey.shade200)),
        ),
        child: Row(
          children: [
            Expanded(
              flex: 22,
              child: Row(
                children: [
                  _avatar(s, 20),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          (s['nama'] ?? 'Staff').toString(),
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontWeight: FontWeight.bold,
                            fontSize: AppTypography.body,
                            color: _navy,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          (s['jabatan'] ?? '-').toString(),
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: AppTypography.small,
                            color: Colors.grey.shade600,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            Expanded(
              flex: 16,
              child: Text(
                '$currentMonthTasks',
                style: const TextStyle(
                  fontSize: AppTypography.small,
                  fontWeight: FontWeight.bold,
                  color: _navy,
                ),
              ),
            ),
            Expanded(
              flex: 12,
              child: Text(

                '$activeCount/$_maxActiveTasks',
                style: TextStyle(

                '${(r['active'] as List).length}',
                style: const TextStyle(

                  fontSize: AppTypography.small,
                  fontWeight: FontWeight.w600,
                  color: activeCount >= _maxActiveTasks
                      ? Colors.orange.shade800
                      : _navy,
                ),
              ),
            ),
            Expanded(
              flex: 12,
              child: Text(
                '${count('Tinggi')}',
                style: TextStyle(
                  fontSize: AppTypography.small,
                  fontWeight: FontWeight.w600,
                  color: Colors.red.shade700,
                ),
              ),
            ),
            Expanded(
              flex: 12,
              child: Text(
                '${count('Sedang')}',
                style: TextStyle(
                  fontSize: AppTypography.small,
                  fontWeight: FontWeight.w600,
                  color: Colors.orange.shade800,
                ),
              ),
            ),
            Expanded(
              flex: 12,
              child: Text(
                '${count('Rendah')}',
                style: TextStyle(
                  fontSize: AppTypography.small,
                  fontWeight: FontWeight.w600,
                  color: Colors.green.shade700,
                ),
              ),
            ),
            Expanded(
              flex: 18,
              child: Align(
                alignment: Alignment.centerLeft,
                child: _workBadge(r['status'] as String),
              ),
            ),
            Expanded(
              flex: 12,
              child: Align(
                alignment: Alignment.centerLeft,
                child: TextButton(
                  onPressed: () => _detail(r),
                  style: TextButton.styleFrom(
                    padding: EdgeInsets.zero,
                    minimumSize: Size.zero,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  child: const Text(
                    'Detail',
                    style: TextStyle(
                      color: _blue,
                      fontWeight: FontWeight.bold,
                      fontSize: AppTypography.small,
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _pager(int pg, int pages) => Container(
    width: double.infinity,
    padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 12),
    decoration: BoxDecoration(
      border: Border(top: BorderSide(color: Colors.grey.shade200)),
    ),
    child: Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        IconButton(
          tooltip: 'Halaman sebelumnya',
          onPressed: pg > 0 ? () => setState(() => page = pg - 1) : null,
          icon: const Icon(Icons.chevron_left),
          color: Colors.grey.shade700,
          disabledColor: Colors.grey.shade300,
          visualDensity: VisualDensity.compact,
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Text(
            '${pg + 1} / $pages',
            style: const TextStyle(
              fontSize: AppTypography.body,
              fontWeight: FontWeight.w500,
              color: _navy,
            ),
          ),
        ),
        IconButton(
          tooltip: 'Halaman berikutnya',
          onPressed: pg < pages - 1
              ? () => setState(() => page = pg + 1)
              : null,
          icon: const Icon(Icons.chevron_right),
          color: Colors.grey.shade700,
          disabledColor: Colors.grey.shade300,
          visualDensity: VisualDensity.compact,
        ),
      ],
    ),
  );

  Widget _mobileList(List<Map<String, dynamic>> rows) => Column(
    children: rows.map((r) {
      final s = r['staff'] as Map<String, dynamic>;
      final active = r['active'] as List<Map<String, dynamic>>;
      final ts = r['tasks'] as List<Map<String, dynamic>>;
      final now = DateTime.now();

      int count(String p) => ts
          .where((t) => t['prioritas'] == p && _givenIn(t, now.month, now.year))
          .length;

      return Container(
        margin: const EdgeInsets.only(bottom: 12),
        padding: const EdgeInsets.all(14),
        decoration: _card(),
        child: Column(
          children: [
            Row(
              children: [
                _avatar(s, 24),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        (s['nama'] ?? 'Staff').toString(),
                        style: const TextStyle(
                          fontWeight: FontWeight.bold,
                          fontSize: AppTypography.section,
                          color: _navy,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        (s['jabatan'] ?? '-').toString(),
                        style: TextStyle(
                          fontSize: AppTypography.small,
                          color: Colors.grey.shade600,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ],
                  ),
                ),
                _workBadge(r['status'] as String),
              ],
            ),
            const SizedBox(height: 12),
            Row(
              children: [

                _mobileStatBox(
                  'Aktif',
                  '${active.length}/$_maxActiveTasks',
                  _blue,
                ),

                _mobileStatBox('Aktif', '${active.length}', _blue),

                _mobileStatBox(
                  'Tinggi',
                  '${count('Tinggi')}',
                  Colors.red.shade700,
                ),
                _mobileStatBox(
                  'Sedang',
                  '${count('Sedang')}',
                  Colors.orange.shade800,
                ),
                _mobileStatBox(
                  'Rendah',
                  '${count('Rendah')}',
                  Colors.green.shade700,
                ),
              ],
            ),
            const SizedBox(height: 10),
            SizedBox(
              width: double.infinity,
              child: OutlinedButton.icon(
                onPressed: () => _detail(r),
                icon: const Icon(Icons.open_in_new, size: 16),
                label: const Text('Lihat Detail Karyawan'),
              ),
            ),
          ],
        ),
      );
    }).toList(),
  );

  Widget _mobileStatBox(String label, String value, Color color) => Expanded(
    child: Container(
      margin: const EdgeInsets.only(right: 4),
      padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 2),
      decoration: BoxDecoration(
        color: color.withOpacity(.08),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        children: [
          Text(
            value,
            style: TextStyle(
              color: color,
              fontWeight: FontWeight.bold,
              fontSize: AppTypography.small,
            ),
          ),
          Text(
            label,
            style: TextStyle(
              color: Colors.grey.shade600,
              fontSize: AppTypography.caption,
            ),
          ),
        ],
      ),
    ),
  );

  Widget _workloadCard(List<Map<String, dynamic>> rows) {
    final now = DateTime.now();


    int totalBy(String p) {
      var n = 0;

      for (final r in rows) {
        for (final t in (r['tasks'] as List<Map<String, dynamic>>)) {
          if (t['prioritas'] == p && _givenIn(t, now.month, now.year)) {
            n++;
          }
        }
      }


    // Jumlah tugas yang diberikan bulan ini untuk seluruh staff, per prioritas.
    int totalBy(String p) {
      var n = 0;
      for (final r in rows) {
        for (final t in (r['tasks'] as List<Map<String, dynamic>>)) {
          if (t['prioritas'] == p && _givenIn(t, now.month, now.year)) n++;
        }
      }

      return n;
    }

    Widget box(String label, Color color, int total) => Expanded(
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 10),
        decoration: BoxDecoration(
          color: color.withOpacity(.08),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: color.withOpacity(.2)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.only(top: 3),
                  child: CircleAvatar(radius: 4, backgroundColor: color),
                ),
                const SizedBox(width: 6),
                Flexible(
                  child: Text(
                    'Prioritas\n$label',
                    style: const TextStyle(
                      fontSize: AppTypography.caption,
                      fontWeight: FontWeight.w600,
                      height: 1.3,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              '$total tugas',
              style: const TextStyle(
                fontWeight: FontWeight.bold,
                fontSize: AppTypography.body,
                color: _navy,
              ),
            ),
          ],
        ),
      ),
    );

    return Container(
      padding: const EdgeInsets.all(18),
      decoration: _card(),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Row(
            children: [
              Icon(Icons.calendar_month, color: _blue, size: 20),
              SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Ringkasan Beban Kerja Bulan Ini',
                  style: TextStyle(fontWeight: FontWeight.bold, color: _navy),
                ),
              ),
            ],
          ),
          Padding(
            padding: const EdgeInsets.only(left: 28, top: 2),
            child: Text(
              '${_months[now.month - 1]} ${now.year}',
              style: TextStyle(
                fontSize: AppTypography.small,
                color: Colors.grey.shade600,
              ),
            ),
          ),
          const SizedBox(height: 14),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              box('Tinggi', Colors.red.shade600, totalBy('Tinggi')),
              const SizedBox(width: 8),
              box('Sedang', Colors.amber.shade700, totalBy('Sedang')),
              const SizedBox(width: 8),
              box('Rendah', Colors.green.shade600, totalBy('Rendah')),
            ],
          ),
          const SizedBox(height: 14),
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: const Color(0xFFEAF3FC),
              borderRadius: BorderRadius.circular(12),
            ),
            child: const Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(Icons.info, color: _blue, size: 16),
                SizedBox(width: 8),
                Expanded(
                  child: Text(

                    'Status karyawan ditentukan berdasarkan jumlah tugas yang sedang berlangsung. Pending tidak dihitung sebagai tugas aktif. Karyawan dianggap sibuk jika memiliki minimal 5 tugas aktif.',

                    'Status karyawan ditentukan per tanggal.\nSatu karyawan mengerjakan satu tugas dalam satu hari, termasuk tugas luar kantor.',

                    style: TextStyle(
                      fontSize: AppTypography.caption,
                      color: Color(0xFF475569),
                      height: 1.4,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _statusInfoCard() {
    Widget item(
      IconData icon,
      Color color,
      String title,
      String l1,
      String l2,
    ) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          CircleAvatar(
            radius: 22,
            backgroundColor: color.withOpacity(.15),
            child: Icon(icon, color: color),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: TextStyle(
                    color: color,
                    fontWeight: FontWeight.bold,
                    fontSize: AppTypography.body,
                  ),
                ),
                const SizedBox(height: 3),
                Text(l1, style: const TextStyle(fontSize: AppTypography.small)),
                Text(
                  l2,
                  style: TextStyle(
                    fontSize: AppTypography.caption,
                    color: Colors.grey.shade600,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );

    return Container(
      padding: const EdgeInsets.all(18),
      decoration: _card(),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Row(
            children: [
              Icon(Icons.assignment_ind, color: _blue, size: 20),
              SizedBox(width: 8),
              Text(
                'Status Karyawan',
                style: TextStyle(fontWeight: FontWeight.bold, color: _navy),
              ),
            ],
          ),
          const Divider(height: 24),
          item(
            Icons.check_circle,
            Colors.green.shade700,
            'Tersedia',

            'Memiliki 0 sampai 4 tugas aktif',
            'Masih bisa menerima tugas baru.',

            'Tidak ada tugas aktif hari ini',
            'Masih bisa menerima tugas baru pada hari ini.',

          ),
          const Divider(height: 8),
          item(
            Icons.work_rounded,
            Colors.orange.shade700,
            'Sibuk',

            'Memiliki minimal 5 tugas aktif',
            'Tidak tersedia untuk menerima tugas tambahan.',

            'Ada tugas aktif yang berjalan hari ini',
            'Tidak bisa diberi tugas di tanggal yang sama.',

          ),
        ],
      ),
    );
  }

  Widget _empty() => Container(
    width: double.infinity,
    padding: const EdgeInsets.all(28),
    decoration: _card(),
    child: const Center(child: Text('Data karyawan tidak ditemukan.')),
  );

  Widget _message(String text) => Center(
    child: Padding(
      padding: const EdgeInsets.all(20),
      child: Text(text, textAlign: TextAlign.center),
    ),
  );

  void _detail(Map<String, dynamic> row) {
    Navigator.push(
      context,
      adminRoute(
        StatusStaffDetailPage(
          staff: Map<String, dynamic>.from(row['staff'] as Map),
          tasks: List<Map<String, dynamic>>.from(row['tasks'] as List),
        ),
      ),
    );
  }
}

// ─────────────────────────── HALAMAN DETAIL STAFF ───────────────────────────

class StatusStaffDetailPage extends StatefulWidget {
  final Map<String, dynamic> staff;
  final List<Map<String, dynamic>> tasks;

  const StatusStaffDetailPage({
    super.key,
    required this.staff,
    required this.tasks,
  });

  @override
  State<StatusStaffDetailPage> createState() => _StatusStaffDetailPageState();
}

class _StatusStaffDetailPageState extends State<StatusStaffDetailPage> {
  late int _selectedMonth;
  late int _selectedYear;
  late List<int> _availableYears;

  @override
  void initState() {
    super.initState();

    final now = DateTime.now();

    _selectedMonth = now.month;
    _selectedYear = now.year;

    final years = <int>{now.year};

    for (final t in widget.tasks) {
      final a = t['mulai'] as DateTime?;
      final b = t['selesai'] as DateTime?;

      if (a != null) years.add(a.year);
      if (b != null) years.add(b.year);
    }

    _availableYears = years.toList()..sort();
  }

  void _showMonthYearPicker() {
    int tempYear = _selectedYear;
    int tempMonth = _selectedMonth;

    showDialog(
      context: context,
      builder: (dialogContext) {
        return StatefulBuilder(
          builder: (context, setDialogState) {
            return AlertDialog(
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(20),
              ),
              titlePadding: const EdgeInsets.all(16),
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 16,
                vertical: 8,
              ),
              title: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  IconButton(
                    icon: const Icon(Icons.chevron_left, color: _blue),
                    onPressed: () {
                      setDialogState(() {
                        tempYear--;
                      });
                    },
                  ),
                  Text(
                    '$tempYear',
                    style: const TextStyle(
                      fontWeight: FontWeight.bold,
                      fontSize: 18,
                      color: _navy,
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.chevron_right, color: _blue),
                    onPressed: () {
                      setDialogState(() {
                        tempYear++;
                      });
                    },
                  ),
                ],
              ),
              content: SizedBox(
                width: 300,
                height: 220,
                child: GridView.builder(
                  shrinkWrap: true,
                  itemCount: 12,
                  gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: 3,
                    childAspectRatio: 2,
                    crossAxisSpacing: 8,
                    mainAxisSpacing: 8,
                  ),
                  itemBuilder: (context, index) {
                    final isSelected = index + 1 == tempMonth;

                    return InkWell(
                      onTap: () {
                        setDialogState(() {
                          tempMonth = index + 1;
                        });
                      },
                      borderRadius: BorderRadius.circular(10),
                      child: Container(
                        decoration: BoxDecoration(
                          color: isSelected ? _blue : Colors.grey.shade100,
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(
                            color: isSelected ? _blue : Colors.transparent,
                          ),
                        ),
                        alignment: Alignment.center,
                        child: Text(
                          _months[index].substring(0, 3),
                          style: TextStyle(
                            fontWeight: FontWeight.bold,
                            fontSize: 13,
                            color: isSelected ? Colors.white : _navy,
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () {
                    final now = DateTime.now();

                    setState(() {
                      _selectedMonth = now.month;
                      _selectedYear = now.year;
                    });

                    Navigator.pop(dialogContext);
                  },
                  child: const Text(
                    'Bulan Ini',
                    style: TextStyle(color: Colors.grey),
                  ),
                ),
                ElevatedButton(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: _blue,
                    foregroundColor: Colors.white,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                  ),
                  onPressed: () {
                    setState(() {
                      _selectedYear = tempYear;
                      _selectedMonth = tempMonth;
                    });

                    Navigator.pop(dialogContext);
                  },
                  child: const Text(
                    'Terapkan',
                    style: TextStyle(fontWeight: FontWeight.bold),
                  ),
                ),
              ],
            );
          },
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final wide = MediaQuery.of(context).size.width >= 900;

    final filteredTasks = widget.tasks
        .where((t) => _overlapsMonth(t, _selectedMonth, _selectedYear))
        .toList();

    // TUGAS AKTIF: hanya Berlangsung.
    final active = filteredTasks.where(_isActive).toList()
      ..sort((a, b) {
        final da = a['deadline'] as DateTime?;
        final db = b['deadline'] as DateTime?;

        if (da == null && db == null) return 0;
        if (da == null) return 1;
        if (db == null) return -1;

        return da.compareTo(db);
      });

    // PENDING: ditampilkan di bagian paling atas.
    final pending =
        filteredTasks.where((t) => t['status'] == 'Pending').toList()
          ..sort((a, b) {
            final da = a['deadline'] as DateTime?;
            final db = b['deadline'] as DateTime?;

            if (da == null && db == null) return 0;
            if (da == null) return 1;
            if (db == null) return -1;

            return da.compareTo(db);
          });

    // Riwayat: semua status selain Pending dan Berlangsung.
    final others =
        filteredTasks
            .where((t) => !_isActive(t) && t['status'] != 'Pending')
            .toList()
          ..sort((a, b) {
            final da = a['deadline'] as DateTime?;
            final db = b['deadline'] as DateTime?;

            if (da == null && db == null) return 0;
            if (da == null) return 1;
            if (db == null) return -1;

            return db.compareTo(da);
          });


    // Kinerja: hanya tugas yang DIBERIKAN pada bulan terpilih.

    int count(String p) => widget.tasks
        .where(
          (t) =>
              t['prioritas'] == p && _givenIn(t, _selectedMonth, _selectedYear),
        )
        .length;


    final totalPeriode = widget.tasks
        .where((t) => _givenIn(t, _selectedMonth, _selectedYear))
        .length;

    // Status karyawan berdasarkan seluruh tugas Berlangsung.
    final dynamicStatus = _isBusy(widget.tasks) ? 'Sibuk' : 'Tersedia';

    // Total seluruh tugas yang diberikan pada periode terpilih (semua prioritas).
    final int totalPeriode = widget.tasks
        .where((t) => _givenIn(t, _selectedMonth, _selectedYear))
        .length;

    // Status ditentukan per tanggal: sibuk bila hari ini ada tugas belum
    // selesai yang rentang tanggalnya mencakup hari ini.
    final dynamicStatus = _busyOn(widget.tasks, DateTime.now())
        ? 'Sibuk'
        : 'Tersedia';


    final phone =
        (widget.staff['no_hp'] ??
                widget.staff['telepon'] ??
                widget.staff['phone'] ??
                '-')
            .toString();

    final bodyContent = SingleChildScrollView(
      padding: EdgeInsets.all(wide ? 24 : 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          TextButton.icon(
            onPressed: () => Navigator.maybePop(context),
            icon: const Icon(Icons.arrow_back_rounded, size: 18),
            label: const Text(
              'Kembali ke Status Staff',
              style: TextStyle(fontWeight: FontWeight.w700),
            ),
            style: TextButton.styleFrom(foregroundColor: _blue),
          ),

          const SizedBox(height: 8),

          // PROFIL STAFF
          Container(
            padding: const EdgeInsets.all(18),
            decoration: _card(),
            child: Row(
              children: [
                _avatar(widget.staff, 30),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        (widget.staff['nama'] ?? 'Staff').toString(),
                        style: const TextStyle(
                          fontSize: AppTypography.subtitle,
                          fontWeight: FontWeight.bold,
                          color: _navy,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        (widget.staff['jabatan'] ?? '-').toString(),
                        style: TextStyle(
                          fontSize: AppTypography.body,
                          color: Colors.grey.shade700,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Row(
                        children: [
                          const Icon(Icons.phone, size: 14, color: _blue),
                          const SizedBox(width: 5),
                          Flexible(
                            child: Text(
                              phone,
                              style: TextStyle(
                                fontSize: AppTypography.small,
                                color: Colors.grey.shade700,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                _workBadge(dynamicStatus),
              ],
            ),
          ),

          const SizedBox(height: 16),

          // PERIODE KINERJA
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            decoration: _card(14),
            child: Row(
              children: [
                const Icon(Icons.calendar_month_rounded, color: _blue),
                const SizedBox(width: 10),
                const Text(
                  'Periode Kinerja:',
                  style: TextStyle(
                    fontWeight: FontWeight.bold,
                    color: _navy,
                    fontSize: AppTypography.body,
                  ),
                ),
                const Spacer(),
                InkWell(
                  onTap: _showMonthYearPicker,
                  borderRadius: BorderRadius.circular(12),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 8,
                    ),
                    decoration: BoxDecoration(
                      color: const Color(0xFFF0F4F8),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: _blue.withOpacity(.3)),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(
                          Icons.calendar_today_rounded,
                          size: 15,
                          color: _blue,
                        ),
                        const SizedBox(width: 8),
                        Text(
                          '${_months[_selectedMonth - 1]} $_selectedYear',
                          style: const TextStyle(
                            fontSize: AppTypography.body,
                            fontWeight: FontWeight.bold,
                            color: _navy,
                          ),
                        ),
                        const SizedBox(width: 4),
                        const Icon(Icons.arrow_drop_down, color: _blue),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),

          const SizedBox(height: 16),

          // TOTAL TUGAS AKTIF
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: const Color(0xFFEAF3FC),
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: _blue.withOpacity(.2)),
            ),
            child: Row(
              children: [

                const Expanded(
                  child: Text(
                    'Total tugas aktif',
                    style: TextStyle(fontWeight: FontWeight.bold, color: _navy),
                  ),
                ),
                Text(
                  '${active.length}/$_maxActiveTasks',
                  style: const TextStyle(
                    fontWeight: FontWeight.bold,
                    color: _navy,
                    fontSize: AppTypography.subtitle,
                  ),

                Row(
                  children: [
                    const Expanded(
                      child: Text(
                        'Total tugas aktif',
                        style: TextStyle(
                          fontWeight: FontWeight.bold,
                          color: _navy,
                        ),
                      ),
                    ),
                    Text(
                      '${active.length}',
                      style: const TextStyle(
                        fontWeight: FontWeight.bold,
                        color: _navy,
                      ),
                    ),
                  ],

                ),
              ],
            ),
          ),

          const SizedBox(height: 18),

          // KINERJA PERIODE
          Text(
            'Kinerja Periode ${_months[_selectedMonth - 1]} $_selectedYear',
            style: const TextStyle(
              fontSize: AppTypography.section,
              fontWeight: FontWeight.bold,
              color: _navy,
            ),
          ),

          const SizedBox(height: 4),

          Text(
            'Dihitung dari tugas yang diberikan pada bulan ini.',
            style: TextStyle(
              fontSize: AppTypography.caption,
              color: Colors.grey.shade600,
            ),
          ),

          const SizedBox(height: 10),

          Row(
            children: [
              for (final p in const [
                'Total',
                'Tinggi',
                'Sedang',
                'Rendah',
              ]) ...[
                Expanded(
                  child: Container(
                    margin: EdgeInsets.only(right: p == 'Rendah' ? 0 : 10),
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: (p == 'Total' ? _blue : _prioColor(p)).withOpacity(
                        .08,
                      ),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                        color: (p == 'Total' ? _blue : _prioColor(p))
                            .withOpacity(.2),
                      ),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            CircleAvatar(
                              radius: 4,
                              backgroundColor: p == 'Total'
                                  ? _blue
                                  : _prioColor(p),
                            ),
                            const SizedBox(width: 6),
                            Text(
                              p,
                              style: const TextStyle(
                                fontSize: AppTypography.caption,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 6),
                        Text(
                          '${p == 'Total' ? totalPeriode : count(p)}',
                          style: TextStyle(
                            fontSize: AppTypography.largeHeading,
                            fontWeight: FontWeight.bold,
                            color: p == 'Total' ? _blue : _prioColor(p),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ],
          ),

          const SizedBox(height: 18),

          // ───────── PENDING DITAMPILKAN PALING ATAS ─────────
          if (pending.isNotEmpty) ...[
            const Text(
              'Pending',
              style: TextStyle(
                fontSize: AppTypography.section,
                fontWeight: FontWeight.bold,
                color: _navy,
              ),
            ),
            const SizedBox(height: 10),
            _taskList(pending, ''),
            const SizedBox(height: 18),
          ],

          // ───────── RINCIAN TUGAS AKTIF ─────────
          const Text(
            'Rincian Tugas Aktif',
            style: TextStyle(
              fontSize: AppTypography.section,
              fontWeight: FontWeight.bold,
              color: _navy,
            ),
          ),

          const SizedBox(height: 10),

          _taskList(
            active,
            'Belum ada tugas yang sedang berlangsung pada periode ini.',
          ),

          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(
              'Hanya tugas dengan status Berlangsung yang dihitung sebagai tugas aktif.',
              style: TextStyle(
                fontSize: AppTypography.caption,
                color: Colors.grey.shade600,
              ),
            ),
          ),

          // ───────── ANTREAN DAN RIWAYAT ─────────
          if (others.isNotEmpty) ...[
            const SizedBox(height: 18),
            const Text(
              'Antrean & Riwayat',
              style: TextStyle(
                fontSize: AppTypography.section,
                fontWeight: FontWeight.bold,
                color: _navy,
              ),
            ),
            const SizedBox(height: 10),
            _taskList(others, ''),
          ],

          const SizedBox(height: 20),
        ],
      ),
    );

    return Scaffold(
      backgroundColor: _bg,
      drawer: wide ? null : const AdminSidebar(currentIndex: 3, isDrawer: true),
      body: Row(
        children: [
          if (wide) const AdminSidebar(currentIndex: 3),
          Expanded(
            child: Column(
              children: [
                AdminHeader(title: 'Detail Status Staff', showSidebar: wide),
                Expanded(child: bodyContent),
              ],
            ),
          ),
        ],
      ),
    );
  }

  // ─────────────────────────── LIST TUGAS ───────────────────────────

  Widget _taskList(List<Map<String, dynamic>> list, String emptyText) {
    if (list.isEmpty) {
      return Container(
        width: double.infinity,
        padding: const EdgeInsets.all(20),
        decoration: _card(14),
        child: Text(
          emptyText,
          style: TextStyle(
            color: Colors.grey.shade600,
            fontSize: AppTypography.body,
          ),
        ),
      );
    }

    return Container(
      decoration: _card(14),
      child: Column(
        children: [
          for (var i = 0; i < list.length; i++)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
              decoration: BoxDecoration(
                border: i == 0
                    ? null
                    : Border(top: BorderSide(color: Colors.grey.shade200)),
              ),
              child: Row(
                children: [
                  _pill(
                    list[i]['prioritas'] as String,
                    _prioColor(list[i]['prioritas'] as String),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      list[i]['judul'].toString(),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: AppTypography.small,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  _pill(
                    list[i]['status'] as String,
                    _statusColor(list[i]['status'] as String),
                  ),
                  const SizedBox(width: 10),
                  Text(
                    _fmtDate(list[i]['deadline'] as DateTime?),
                    style: TextStyle(
                      fontSize: AppTypography.caption,
                      color: Colors.grey.shade600,
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}