import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:file_saver/file_saver.dart';
import 'package:flutter/material.dart';
import '../../theme/app_theme.dart';
import 'package:http/http.dart' as http;
import 'package:url_launcher/url_launcher.dart';
import '../../services/supabase_storage_service.dart';
import '../../widgets/simtas_file_preview_page.dart';
import '../../services/riwayat_file_service.dart';
import '../../widgets/admin_header.dart';
import 'admin_sidebar.dart';

// ───────────────────────── Helper data (di luar State) ─────────────────────────

/// Nama field yang mungkin berisi pemberi tugas (uid atau nama atasan).
const _atasanKeys = [
  'atasan_uid',
  'atasan_id',
  'atasan_nama',
  'atasan',
  'pemberi_tugas_uid',
  'pemberi_tugas_id',
  'pemberi_tugas',
  'dibuat_oleh_uid',
  'dibuat_oleh',
  'created_by',
  'assigned_by',
  'diberikan_oleh',
];

/// Nama field yang mungkin berisi orang yang menyetujui (ACC) tugas.
const _penyetujuKeys = [
  'disetujui_oleh',
  'disetujui_oleh_uid',
  'approved_by',
  'acc_oleh',
];

/// Nama field (array di dokumen penugasan) yang mungkin menyimpan log status.
const _historyKeys = [
  'riwayat_status',
  'riwayat',
  'log_status',
  'timeline',
  'history',
  'status_history',
];

String _s(dynamic v) => (v ?? '').toString().trim();

/// Ambil nilai pertama yang tidak kosong dari daftar key.
dynamic _first(Map<String, dynamic>? m, List<String> keys) {
  if (m == null) return null;
  for (final k in keys) {
    final v = m[k];
    if (v == null) continue;
    if (v is List && v.isEmpty) continue;
    if (v.toString().trim().isEmpty) continue;
    return v;
  }
  return null;
}

DateTime? _parseDate(dynamic value) {
  if (value is Timestamp) return value.toDate();
  if (value is DateTime) return value;
  if (value is String && value.isNotEmpty) return DateTime.tryParse(value);
  return null;
}

/// Cocokkan nilai mentah (uid / nama) dengan user yang terdaftar di database.
String? _personFromRaw(dynamic raw, Map<String, Map<String, dynamic>> users) {
  final r = _s(raw);
  if (r.isEmpty) return null;
  final byId = users[r];
  if (byId != null && _s(byId['nama']).isNotEmpty) return _s(byId['nama']);
  final low = r.toLowerCase();
  for (final u in users.values) {
    if (_s(u['nama']).toLowerCase() == low) return _s(u['nama']);
  }
  return null;
}

/// Cari data staff di koleksi users berdasarkan uid, NIP, lalu nama.
Map<String, dynamic>? _findStaff(
  Map<String, dynamic> a,
  Map<String, Map<String, dynamic>> users,
) {
  for (final k in const ['staff_uid', 'staff_id', 'uid_staff', 'user_id']) {
    final id = _s(a[k]);
    if (id.isNotEmpty && users[id] != null) return users[id];
  }
  final nip = _s(_first(a, ['staff_nip', 'nip_staff']));
  final name = _s(_first(a, ['staff_nama', 'nama_staff'])).toLowerCase();
  if (nip.isNotEmpty) {
    for (final u in users.values) {
      if (_s(u['nip']) == nip) return u;
    }
  }
  if (name.isNotEmpty) {
    for (final u in users.values) {
      if (_s(u['nama']).toLowerCase() == name) return u;
    }
  }
  return null;
}

/// Nama atasan harus sesuai user yang terdaftar di database.
String _resolveAtasan(
  Map<String, dynamic> a,
  Map<String, dynamic> t,
  Map<String, Map<String, dynamic>> users,
  List<Map<String, dynamic>> pool, {
  List<String> extraKeys = const [],
}) {
  for (final src in [a, t]) {
    for (final k in [...extraKeys, ..._atasanKeys]) {
      final n = _personFromRaw(src[k], users);
      if (n != null) return n;
    }
  }
  if (pool.length == 1) return _s(pool.first['nama']);
  return '-';
}

String _extOf(String name) {
  final i = name.lastIndexOf('.');
  return i < 0 ? '' : name.substring(i + 1).toLowerCase();
}

bool _isImageExt(String ext) =>
    const ['jpg', 'jpeg', 'png', 'gif', 'webp', 'bmp'].contains(ext);

String _extFromMime(String mime) {
  switch (mime.toLowerCase()) {
    case 'application/pdf':
      return 'pdf';
    case 'image/png':
      return 'png';
    case 'image/jpeg':
      return 'jpg';
    case 'application/msword':
      return 'doc';
    case 'application/vnd.openxmlformats-officedocument.wordprocessingml.document':
      return 'docx';
    case 'application/vnd.ms-excel':
      return 'xls';
    case 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet':
      return 'xlsx';
    default:
      return 'pdf';
  }
}

String _fmtSize(int bytes) {
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
  return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
}

/// Kumpulkan semua lampiran hasil pekerjaan dari dokumen penugasan.
List<Map<String, dynamic>> _extractFiles(
  Map<String, dynamic> a, [
  String assignmentId = '',
]) {
  final out = <Map<String, dynamic>>[];
  final seen = <String>{};
  final nameField = _s(
    _first(a, ['file_hasil_nama', 'file_nama', 'nama_file', 'lampiran_nama']),
  );
  final mimeField = _s(_first(a, ['file_hasil_mime', 'file_mime', 'mime']));

  void push({
    String url = '',
    String b64 = '',
    String nama = '',
    String mime = '',
  }) {
    var data = b64;
    var m = mime;
    if (data.startsWith('data:')) {
      final comma = data.indexOf(',');
      if (comma > 0) {
        final header = data.substring(5, comma);
        m = header.split(';').first;
        data = data.substring(comma + 1);
      }
    }
    final key = url.isNotEmpty ? url : data.hashCode.toString();
    if ((url.isEmpty && data.isEmpty) || !seen.add(key)) return;
    out.add({'url': url, 'b64': data, 'nama': nama, 'mime': m});
  }

  void add(dynamic v, {bool base64Field = false}) {
    if (v == null) return;
    if (v is List) {
      for (final e in v) {
        add(e, base64Field: base64Field);
      }
      return;
    }
    if (v is Map) {
      final m = Map<String, dynamic>.from(v);
      push(
        url: _s(_first(m, ['url', 'link', 'file_url', 'downloadUrl'])),
        b64: _s(_first(m, ['base64', 'file_base64', 'data'])),
        nama: _s(_first(m, ['nama', 'name', 'file_nama', 'filename'])),
        mime: _s(_first(m, ['mime', 'type'])),
      );
      return;
    }
    final s = _s(v);
    if (s.isEmpty) return;
    if (s.startsWith('http')) {
      push(url: s, nama: nameField, mime: mimeField);
    } else if (base64Field || s.startsWith('data:') || s.length > 200) {
      push(b64: s, nama: nameField, mime: mimeField);
    }
  }

  for (final k in const [
    'file_hasil_url',
    'file_hasil',
    'lampiran',
    'file_url',
    'hasil_url',
  ]) {
    add(a[k]);
  }
  for (final k in const ['file_hasil_base64', 'file_base64']) {
    add(a[k], base64Field: true);
  }
  // File hasil yang disimpan di Supabase hanya punya path (tanpa URL):
  // URL sementara diminta saat file dilihat / diunduh.
  final path = _s(a['file_hasil_path']);
  if (path.isNotEmpty && out.isEmpty) {
    out.add({
      'url': '',
      'b64': '',
      'nama': nameField.isNotEmpty ? nameField : path.split('/').last,
      'mime': mimeField,
    });
  }
  for (final f in out) {
    f['path'] = path;
    f['aid'] = assignmentId;
  }
  return out;
}

/// Satu kejadian pada alur status sebuah tugas.
class _Ev {
  final String label;
  final DateTime? time;
  final String actor;
  final String note;
  const _Ev(this.label, this.time, this.actor, this.note);
}

String _evLabel(String raw) {
  final r = raw.toLowerCase();
  if (r.contains('tolak')) return 'Kendala Ditolak';
  if (r.contains('revisi')) return 'Revisi';
  if (r.contains('kendala')) return 'Terkendala';
  if (r.contains('kumpul')) return 'Dikumpulkan';
  if (r.contains('setuju') || r.contains('acc') || r.contains('selesai')) {
    return 'Disetujui';
  }
  if (r.contains('berlangsung') || r.contains('kerja') || r.contains('mulai')) {
    return 'Dikerjakan';
  }
  if (r.contains('beri') ||
      r.contains('pending') ||
      r.contains('antre') ||
      r.contains('menunggu')) {
    return 'Diberikan';
  }
  return raw.isEmpty ? 'Update' : raw;
}

bool _byAtasan(String label) =>
    label == 'Diberikan' ||
    label == 'Revisi' ||
    label == 'Disetujui' ||
    label == 'Kendala Ditolak';

Color _evColor(String label) {
  switch (label) {
    case 'Diberikan':
      return AppPalette.blue;
    case 'Dikerjakan':
      return Colors.orange.shade800;
    case 'Terkendala':
      return Colors.red.shade700;
    case 'Kendala Ditolak':
      return const Color(0xFFB42318);
    case 'Revisi':
      return Colors.deepOrange.shade600;
    case 'Dikumpulkan':
      return Colors.deepPurple.shade400;
    case 'Disetujui':
      return Colors.green.shade700;
    default:
      return Colors.blueGrey.shade600;
  }
}

IconData _evIcon(String label) {
  switch (label) {
    case 'Diberikan':
      return Icons.assignment_ind_rounded;
    case 'Dikerjakan':
      return Icons.play_circle_fill_rounded;
    case 'Terkendala':
      return Icons.report_problem_rounded;
    case 'Kendala Ditolak':
      return Icons.cancel_rounded;
    case 'Revisi':
      return Icons.edit_note_rounded;
    case 'Dikumpulkan':
      return Icons.upload_file_rounded;
    case 'Disetujui':
      return Icons.check_circle;
    default:
      return Icons.circle;
  }
}

String _statusKendalaLabel(String raw) {
  switch (raw.toLowerCase()) {
    case 'menunggu_review':
      return 'Menunggu Review';
    case 'dalam_penanganan':
      return 'Dalam Penanganan';
    case 'menunggu_konfirmasi':
      return 'Menunggu Konfirmasi';
    case 'selesai':
      return 'Selesai';
    case 'ditolak':
      return 'Ditolak';
    default:
      return raw.isEmpty ? '-' : raw;
  }
}

// ───────────────────────────────── Halaman ─────────────────────────────────

class RiwayatTugasStaffPage extends StatefulWidget {
  const RiwayatTugasStaffPage({super.key});

  @override
  State<RiwayatTugasStaffPage> createState() => _RiwayatTugasStaffPageState();
}

class _RiwayatTugasStaffPageState extends State<RiwayatTugasStaffPage>
    with AutomaticKeepAliveClientMixin {
  static const Color navy = AppPalette.navy;
  static const Color blue = AppPalette.blue;
  static const Color sky = AppPalette.sky;
  static const Color background = AppPalette.background;

  static const double _sidebarBreakpoint = 900;
  static const int _sidebarIndex = 5;
  static const int _perPage = 10;

  static const List<String> _monthNames = [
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

  final FirebaseFirestore _firestore = FirebaseFirestore.instance;
  final SupabaseStorageService _storage = SupabaseStorageService();

  /// Cache user terdaftar (id -> data), diisi saat data dibangun.
  Map<String, Map<String, dynamic>> _usersById = {};

  String pencarian = '';
  int page = 0;

  /// 0 = semua bulan, 1..12 = bulan tertentu.
  int _selectedMonth = 0;

  /// 0 = semua tahun, selain itu = tahun tertentu.
  int _selectedYear = 0;

  @override
  bool get wantKeepAlive => true;

  BoxDecoration _card([double r = 16]) => BoxDecoration(
    color: Colors.white,
    borderRadius: BorderRadius.circular(r),
    boxShadow: [
      BoxShadow(
        color: navy.withOpacity(.05),
        blurRadius: 14,
        offset: const Offset(0, 4),
      ),
    ],
  );

  Color _prioColor(String p) {
    final str = p.toLowerCase();
    if (str.contains('tinggi') || str == 'high') return Colors.red.shade600;
    if (str.contains('rendah') || str == 'low') return Colors.green.shade600;
    return Colors.amber.shade700;
  }

  Widget _pill(String text, Color color, IconData icon) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
    decoration: BoxDecoration(
      color: color.withOpacity(.12),
      borderRadius: BorderRadius.circular(20),
    ),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 12, color: color),
        const SizedBox(width: 4),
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

  Widget _prioPill(String p) => _pill(p, _prioColor(p), Icons.flag_rounded);

  Widget _donePill(String text) =>
      _pill(text, Colors.green.shade700, Icons.check_circle);

  Widget _avatar(double radius, [String foto = '']) {
    ImageProvider? image;
    if (foto.isNotEmpty) {
      try {
        image = MemoryImage(base64Decode(foto));
      } catch (_) {}
    }
    return CircleAvatar(
      radius: radius,
      backgroundColor: const Color(0xFFEAF3FC),
      backgroundImage: image,
      child: image == null
          ? Icon(Icons.person, color: blue, size: radius + 3)
          : null,
    );
  }

  String _fmt(DateTime? d, [String? jam]) {
    if (d == null) return '-';
    const months = [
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
    final base =
        '${d.day.toString().padLeft(2, '0')} ${months[d.month - 1]} ${d.year}';
    return jam == null ? base : '$base, $jam';
  }

  /// Tanggal + jam (jam disembunyikan bila data hanya berisi tanggal).
  String _fmtDT(DateTime? d) {
    if (d == null) return 'Waktu tidak tercatat';
    if (d.hour == 0 && d.minute == 0) return _fmt(d);
    final hh = d.hour.toString().padLeft(2, '0');
    final mm = d.minute.toString().padLeft(2, '0');
    return _fmt(d, '$hh:$mm');
  }

  bool get _periodActive => _selectedMonth != 0 || _selectedYear != 0;

  String get _periodLabel {
    if (!_periodActive) return 'Semua Periode';
    final bulan = _selectedMonth == 0
        ? 'Semua Bulan'
        : _monthNames[_selectedMonth - 1];
    final tahun = _selectedYear == 0 ? 'Semua Tahun' : '$_selectedYear';
    return '$bulan $tahun';
  }

  // ─────────────────────────── Olah Data Firestore ───────────────────────────

  /// Gabungkan penugasan + tugas + users secara sinkron.
  List<Map<String, dynamic>> _buildHistory(
    List<QueryDocumentSnapshot<Map<String, dynamic>>> assignments,
    Map<String, Map<String, dynamic>> tugas,
    List<QueryDocumentSnapshot<Map<String, dynamic>>> userDocs,
  ) {
    final users = {for (final d in userDocs) d.id: d.data()};
    _usersById = users;

    var pool = users.values
        .where((u) => _s(u['role']).toLowerCase() == 'atasan')
        .toList();
    if (pool.isEmpty) {
      pool = users.values
          .where((u) => _s(u['role']).toLowerCase() == 'admin')
          .toList();
    }

    final result = <Map<String, dynamic>>[];

    for (final item in assignments) {
      final aData = item.data();
      final status = (aData['status'] ?? '').toString().toLowerCase();
      if (status != 'disetujui' && status != 'selesai') continue;

      final tid = (aData['tugas_id'] ?? '').toString();
      final tData = tugas[tid] ?? <String, dynamic>{};
      final judul = (tData['judul'] ?? 'Tanpa Judul').toString();

      // Staff: jabatan & foto diambil dari database users.
      final staffUser = _findStaff(aData, users);
      final staffNama =
          _s(_first(aData, ['staff_nama', 'nama_staff'])).isNotEmpty
          ? _s(_first(aData, ['staff_nama', 'nama_staff']))
          : (_s(staffUser?['nama']).isNotEmpty
                ? _s(staffUser?['nama'])
                : 'Staff');
      final jabatanUser = _s(staffUser?['jabatan']);
      final jabatanAssign = _s(aData['staff_jabatan']);
      final jabatan = jabatanUser.isNotEmpty
          ? jabatanUser
          : (jabatanAssign.isNotEmpty ? jabatanAssign : '-');

      final atasan = _resolveAtasan(aData, tData, users, pool);
      final penyetuju = _resolveAtasan(
        aData,
        tData,
        users,
        pool,
        extraKeys: _penyetujuKeys,
      );

      result.add({
        'id': item.id,
        'tugas_id': tid,
        'staff_uid': _s(
          _first(aData, ['staff_uid', 'staff_id', 'uid_staff', 'user_id']),
        ),
        'staff': staffNama,
        'jabatan': jabatan,
        'foto': _s(staffUser?['foto_base64']),
        'judul': judul,
        'prioritas': (tData['prioritas'] ?? 'Sedang').toString(),
        'deskripsi': _s(tData['deskripsi']).isEmpty
            ? 'Tidak ada deskripsi.'
            : _s(tData['deskripsi']),
        'atasan': atasan,
        'penyetuju': penyetuju,
        'files': _extractFiles(aData, item.id),
        'mulai': _parseDate(
          tData['tanggal_mulai_tugas'] ?? tData['created_at'],
        ),
        'status_akhir': status,
        'selesai': _parseDate(
          tData['tanggal_selesai_tugas'] ?? aData['updated_at'],
        ),
        'a': aData,
        't': tData,
      });
    }

    // Terbaru di atas; yang tanggalnya kosong di paling bawah.
    result.sort((a, b) {
      final da = a['selesai'] as DateTime?;
      final db = b['selesai'] as DateTime?;
      if (da == null && db == null) return 0;
      if (da == null) return 1;
      if (db == null) return -1;
      return db.compareTo(da);
    });
    return result;
  }

  /// Data tambahan saat detail dibuka: sub-koleksi riwayat & laporan kendala.
  Future<Map<String, List<Map<String, dynamic>>>> _loadExtra(
    Map<String, dynamic> t,
  ) async {
    final id = t['id'] as String;
    final tid = t['tugas_id'] as String;
    final staffUid = t['staff_uid'] as String;
    final staffNama = (t['staff'] as String).toLowerCase();

    final sub = <Map<String, dynamic>>[];
    final kendala = <Map<String, dynamic>>[];
    final pengumpulan = <Map<String, dynamic>>[];
    final revisi = <Map<String, dynamic>>[];

    try {
      final s = await _firestore
          .collection('penugasan')
          .doc(id)
          .collection('riwayat_status')
          .get();
      for (final d in s.docs) {
        sub.add(d.data());
      }
    } catch (_) {}

    try {
      final seen = <String>{};
      final queries = <Future<QuerySnapshot<Map<String, dynamic>>>>[
        _firestore
            .collection('laporan_kendala')
            .where('penugasan_id', isEqualTo: id)
            .get(),
        if (tid.isNotEmpty)
          _firestore
              .collection('laporan_kendala')
              .where('tugas_id', isEqualTo: tid)
              .get(),
      ];
      for (final f in queries) {
        QuerySnapshot<Map<String, dynamic>> snap;
        try {
          snap = await f;
        } catch (_) {
          continue;
        }
        for (final d in snap.docs) {
          if (!seen.add(d.id)) continue;
          final k = d.data();
          // Jika dicari lewat tugas_id, pastikan laporan milik staff ini.
          final kUid = _s(
            _first(k, ['staff_uid', 'staff_id', 'uid_staff', 'user_id']),
          );
          final kNama = _s(
            _first(k, ['staff_nama', 'nama_staff']),
          ).toLowerCase();
          final sameStaff =
              (kUid.isEmpty && kNama.isEmpty) ||
              (kUid.isNotEmpty && kUid == staffUid) ||
              (kNama.isNotEmpty && kNama == staffNama);
          if (_s(k['penugasan_id']) == id || sameStaff)
            kendala.add({'_id': d.id, ...k});
        }
      }
    } catch (_) {}

    // Riwayat pengerjaan dan revisi dipasangkan menggunakan revisi_id.
    try {
      final snap = await _firestore
          .collection('penugasan')
          .doc(id)
          .collection('riwayat_pengumpulan')
          .get();
      for (final doc in snap.docs) {
        pengumpulan.add({'_id': doc.id, ...doc.data()});
      }
      pengumpulan.sort(
        (a, b) => (_parseDate(a['created_at']) ?? DateTime(1970)).compareTo(
          _parseDate(b['created_at']) ?? DateTime(1970),
        ),
      );
    } catch (e) {
      pengumpulan.add({'_error': e.toString()});
    }
    try {
      final snap = await _firestore
          .collection('penugasan')
          .doc(id)
          .collection('riwayat_revisi')
          .get();
      for (final doc in snap.docs) {
        revisi.add({'_id': doc.id, ...doc.data()});
      }
      revisi.sort(
        (a, b) => (_parseDate(a['created_at']) ?? DateTime(1970)).compareTo(
          _parseDate(b['created_at']) ?? DateTime(1970),
        ),
      );
    } catch (e) {
      revisi.add({'_error': e.toString()});
    }
    // Hanya laporan milik penugasan yang sedang dibuka.
    kendala.removeWhere((k) => _s(k['penugasan_id']) != id);
    for (final k in kendala) {
      try {
        final laporanId = _s(k['_id']);
        if (laporanId.isEmpty) continue;
        final snap = await _firestore
            .collection('laporan_kendala')
            .doc(laporanId)
            .collection('riwayat')
            .get();
        final riw = snap.docs.map((d) => {'_id': d.id, ...d.data()}).toList()
          ..sort(
            (a, b) => (_parseDate(a['created_at']) ?? DateTime(1970)).compareTo(
              _parseDate(b['created_at']) ?? DateTime(1970),
            ),
          );
        k['_riwayat'] = riw;
      } catch (e) {
        k['_riwayat_error'] = e.toString();
      }
    }
    kendala.sort(
      (a, b) => (_parseDate(a['created_at']) ?? DateTime(1970)).compareTo(
        _parseDate(b['created_at']) ?? DateTime(1970),
      ),
    );
    if (tid.isNotEmpty && kendala.isNotEmpty) {
      try {
        await _firestore.collection('tugas').doc(tid).update({
          'riwayat_kendala_cache.$id': kendala,
        });
      } catch (_) {}
    }
    return {
      'sub': sub,
      'kendala': kendala,
      'pengumpulan': pengumpulan,
      'revisi': revisi,
    };
  }

  /// Susun alur status lengkap: diberikan → dikerjakan → kendala/revisi → ACC.
  List<_Ev> _buildTimeline(
    Map<String, dynamic> t,
    Map<String, List<Map<String, dynamic>>> extra,
  ) {
    final a = Map<String, dynamic>.from(t['a'] as Map);
    final tk = Map<String, dynamic>.from(t['t'] as Map);
    final staff = t['staff'] as String;
    final atasan = t['atasan'] as String;
    final penyetuju = t['penyetuju'] as String;
    final mulai = t['mulai'] as DateTime?;
    final selesai = t['selesai'] as DateTime?;

    _Ev diberikan() => _Ev(
      'Diberikan',
      _parseDate(
            _first(tk, ['tanggal_tugas_diberikan', 'created_at']) ??
                _first(a, ['created_at', 'tanggal_diberikan', 'assigned_at']),
          ) ??
          mulai,
      atasan,
      'Tugas diberikan kepada $staff.',
    );

    _Ev disetujui() => _Ev(
      'Disetujui',
      _parseDate(
            _first(a, [
              'tanggal_disetujui',
              'disetujui_at',
              'approved_at',
              'selesai_at',
            ]),
          ) ??
          selesai,
      penyetuju,
      _s(_first(a, ['catatan_atasan', 'catatan_persetujuan'])),
    );

    // 1) Log status yang tersimpan di database (array / sub-koleksi).
    final entries = <_Ev>[];
    for (final k in _historyKeys) {
      final v = a[k];
      if (v is List) {
        for (final e in v) {
          if (e is Map) {
            entries.add(
              _evFromMap(Map<String, dynamic>.from(e), staff, atasan),
            );
          }
        }
      }
    }
    for (final m in extra['sub'] ?? const <Map<String, dynamic>>[]) {
      entries.add(_evFromMap(m, staff, atasan));
    }

    final revisiNote = _s(a['catatan_revisi']);
    final ev = <_Ev>[];

    if (entries.isNotEmpty) {
      if (!entries.any((e) => e.label == 'Diberikan')) ev.add(diberikan());
      ev.addAll(entries);
      if (!ev.any((e) => e.label == 'Disetujui')) ev.add(disetujui());
    } else {
      // 2) Belum ada log: susun dari field yang tersedia.
      ev.add(diberikan());
      ev.add(
        _Ev(
          'Dikerjakan',
          _parseDate(
                _first(a, ['tanggal_mulai_kerja', 'mulai_at', 'started_at']),
              ) ??
              mulai,
          staff,
          (mulai != null || selesai != null)
              ? 'Periode pengerjaan: ${_fmt(mulai)} – ${_fmt(selesai)}'
              : '',
        ),
      );
      ev.add(
        _Ev(
          'Dikumpulkan',
          _parseDate(
            _first(a, [
              'tanggal_dikumpulkan',
              'dikumpulkan_at',
              'submitted_at',
            ]),
          ),
          staff,
          '',
        ),
      );
      ev.add(disetujui());
    }

    // Sisipkan riwayat revisi dari sub-koleksi `riwayat_revisi` atau field `catatan_revisi`.
    if (!ev.any((e) => e.label == 'Revisi')) {
      final revList = (extra['revisi'] ?? const <Map<String, dynamic>>[])
          .where((e) => !e.containsKey('_error'))
          .toList();
      final idx = ev.lastIndexWhere((e) => e.label == 'Disetujui');
      var pos = idx < 0 ? ev.length : idx;
      if (revList.isNotEmpty) {
        for (final r in revList) {
          ev.insert(
            pos++,
            _Ev(
              'Revisi',
              _parseDate(_first(r, ['created_at', 'updated_at', 'tanggal'])),
              atasan,
              _s(_first(r, ['catatan_atasan', 'catatan', 'keterangan'])),
            ),
          );
        }
      } else if (revisiNote.isNotEmpty) {
        ev.insert(
          pos,
          _Ev(
            'Revisi',
            _parseDate(_first(a, ['tanggal_revisi', 'revisi_at'])),
            atasan,
            revisiNote,
          ),
        );
      }
    }

    // Laporan kendala dari koleksi laporan_kendala (termasuk kendala berulang & Kendala Ditolak).
    if (!ev.any((e) => e.label == 'Terkendala')) {
      final idx = ev.lastIndexWhere((e) => e.label == 'Disetujui');
      var pos = idx < 0 ? ev.length : idx;
      for (final k in extra['kendala'] ?? const <Map<String, dynamic>>[]) {
        final riwayatLama = k['_riwayat'];
        if (riwayatLama is List) {
          for (final h in riwayatLama) {
            if (h is Map) {
              ev.insert(
                pos++,
                _Ev(
                  'Terkendala',
                  _parseDate(
                    _first(Map<String, dynamic>.from(h), [
                      'created_at',
                      'tanggal',
                      'waktu',
                    ]),
                  ),
                  staff,
                  _s(h['deskripsi_sebelumnya']).isNotEmpty
                      ? _s(h['deskripsi_sebelumnya'])
                      : _s(h['feedback']),
                ),
              );
            }
          }
        }

        final kTime = _parseDate(
          _first(k, [
            'created_at',
            'tanggal_laporan',
            'tanggal',
            'waktu',
            'timestamp',
            'dibuat_at',
          ]),
        );
        final kDesc = _s(
          _first(k, [
            'deskripsi',
            'alasan',
            'keterangan',
            'isi',
            'kendala',
            'catatan',
            'judul',
          ]),
        );
        ev.insert(pos++, _Ev('Terkendala', kTime, staff, kDesc));

        // Jika laporan kendala ditolak oleh atasan, tambahkan step "Kendala Ditolak".
        final kStatus = _s(k['status']).toLowerCase();
        final alasanTolak = _s(k['alasan_penolakan']);
        if (kStatus == 'ditolak' || alasanTolak.isNotEmpty) {
          final rejectTime =
              _parseDate(
                _first(k, ['rejected_at', 'ditolak_at', 'updated_at']),
              ) ??
              kTime;
          final penolak =
              _personFromRaw(k['ditangani_oleh'], _usersById) ?? atasan;
          ev.insert(
            pos++,
            _Ev(
              'Kendala Ditolak',
              rejectTime,
              penolak,
              alasanTolak.isNotEmpty
                  ? 'Alasan penolakan: $alasanTolak'
                  : 'Laporan kendala ditolak oleh atasan.',
            ),
          );
        }
      }
    }

    // Urutkan stabil berdasarkan waktu; event tanpa waktu mengikuti sebelumnya.
    DateTime? last;
    final keys = <DateTime>[];
    for (final e in ev) {
      last = e.time ?? last;
      keys.add(last ?? DateTime.fromMillisecondsSinceEpoch(0));
    }
    int stageRank(String label) {
      if (label == 'Diberikan') return 0;
      if (label == 'Disetujui') return 2;
      return 1;
    }

    final idx = List<int>.generate(ev.length, (i) => i)
      ..sort((x, y) {
        final rx = stageRank(ev[x].label);
        final ry = stageRank(ev[y].label);
        if (rx != ry) return rx.compareTo(ry);
        final c = keys[x].compareTo(keys[y]);
        return c != 0 ? c : x.compareTo(y);
      });
    return [for (final i in idx) ev[i]];
  }

  _Ev _evFromMap(Map<String, dynamic> m, String staff, String atasan) {
    final label = _evLabel(
      _s(_first(m, ['status', 'aksi', 'label', 'judul', 'tipe'])),
    );
    final time = _parseDate(
      _first(m, [
        'waktu',
        'tanggal',
        'timestamp',
        'created_at',
        'dibuat_at',
        'at',
      ]),
    );
    final note = _s(
      _first(m, [
        'catatan',
        'keterangan',
        'note',
        'alasan',
        'pesan',
        'deskripsi',
      ]),
    );
    final oleh = _personFromRaw(
      _first(m, ['oleh_nama', 'oleh', 'by', 'actor', 'user_id', 'uid']),
      _usersById,
    );
    return _Ev(label, time, oleh ?? (_byAtasan(label) ? atasan : staff), note);
  }

  // ───────────────────────────── Unduh & Pratinjau ─────────────────────────────

  String _fileName(Map<String, dynamic> f, Map<String, dynamic> item) {
    var n = _s(f['nama']);
    if (n.isEmpty) {
      final url = _s(f['url']);
      if (url.isNotEmpty) {
        try {
          final segs = Uri.parse(url).pathSegments;
          if (segs.isNotEmpty) n = segs.last.split('/').last;
        } catch (_) {}
      }
    }
    if (n.isEmpty) {
      n = '${_s(item['judul']).replaceAll(RegExp(r'[^\w\-]+'), '_')}_Hasil';
    }
    if (_extOf(n).isEmpty) n = '$n.${_extFromMime(_s(f['mime']))}';
    return n;
  }

  /// Untuk file yang hanya punya path (Supabase): minta URL sementara dulu.
  Future<Map<String, dynamic>> _resolveFile(Map<String, dynamic> f) async {
    if (_s(f['url']).isNotEmpty || _s(f['b64']).isNotEmpty) return f;
    final aid = _s(f['aid']);
    final path = _s(f['path']);
    if (aid.isEmpty || path.isEmpty) return f;
    try {
      final url = await ambilUrlFileHasil(aid, path: path);
      return {...f, 'url': url};
    } catch (e) {
      debugPrint('[riwayat] gagal ambil url file: $e');
      return f;
    }
  }

  Future<Uint8List?> _fileBytes(Map<String, dynamic> f) async {
    final b64 = _s(f['b64']);
    if (b64.isNotEmpty) {
      try {
        return base64Decode(b64.replaceAll(RegExp(r'\s'), ''));
      } catch (_) {
        return null;
      }
    }
    final url = _s(f['url']);
    if (url.isEmpty) return null;
    try {
      final r = await http.get(Uri.parse(url));
      if (r.statusCode == 200) return r.bodyBytes;
    } catch (_) {}
    return null;
  }

  Future<void> _downloadFile(
    BuildContext ctx,
    Map<String, dynamic> f,
    String name,
  ) async {
    final messenger = ScaffoldMessenger.of(ctx);
    messenger.showSnackBar(SnackBar(content: Text('Mengunduh $name...')));

    f = await _resolveFile(f);
    final bytes = await _fileBytes(f);
    if (bytes != null) {
      final ext = _extOf(name);
      final base = ext.isEmpty
          ? name
          : name.substring(0, name.length - ext.length - 1);
      try {
        await FileSaver.instance.saveFile(
          name: base,
          bytes: bytes,
          ext: ext,
          mimeType: MimeType.other,
        );
        messenger.showSnackBar(
          SnackBar(content: Text('File "$name" berhasil diunduh')),
        );
        return;
      } catch (_) {}
    }

    // Cadangan: buka tautan di browser agar bisa disimpan manual.
    final url = _s(f['url']);
    if (url.isNotEmpty) {
      try {
        if (await launchUrl(
          Uri.parse(url),
          mode: LaunchMode.externalApplication,
        )) {
          return;
        }
      } catch (_) {}
    }
    messenger.showSnackBar(
      const SnackBar(content: Text('Gagal mengunduh file')),
    );
  }

  Future<void> _previewFile(
    BuildContext ctx,
    Map<String, dynamic> f,
    String name,
  ) async {
    final messenger = ScaffoldMessenger.of(ctx);
    f = await _resolveFile(f);
    final ext = _extOf(name);
    final url = _s(f['url']);

    if (_isImageExt(ext)) {
      final bytes = _s(f['b64']).isNotEmpty ? await _fileBytes(f) : null;
      if (!ctx.mounted) return;
      showDialog(
        context: ctx,
        builder: (dctx) => Dialog(
          clipBehavior: Clip.antiAlias,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
          ),
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: 800,
              maxHeight: MediaQuery.of(dctx).size.height * 0.85,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 8, 8),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          name,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontWeight: FontWeight.bold,
                            color: navy,
                          ),
                        ),
                      ),
                      IconButton(
                        onPressed: () => Navigator.pop(dctx),
                        icon: const Icon(Icons.close),
                      ),
                    ],
                  ),
                ),
                const Divider(height: 1),
                Flexible(
                  child: InteractiveViewer(
                    child: bytes != null
                        ? Image.memory(bytes, fit: BoxFit.contain)
                        : Image.network(
                            url,
                            fit: BoxFit.contain,
                            errorBuilder: (_, __, ___) => const Padding(
                              padding: EdgeInsets.all(30),
                              child: Text('Gambar tidak dapat ditampilkan.'),
                            ),
                          ),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
      return;
    }

    // PDF / dokumen lain: tampilkan di dalam aplikasi.
    if (url.isNotEmpty || _s(f['b64']).isNotEmpty) {
      final bytes = await _fileBytes(f);
      if (!ctx.mounted) return;
      await Navigator.of(ctx).push(
        MaterialPageRoute<void>(
          builder: (_) => SimtasFilePreviewPage(
            namaFile: name,
            bytes: bytes ?? Uint8List(0),
            externalUrl: url,
          ),
        ),
      );
      return;
    }
    messenger.showSnackBar(
      const SnackBar(
        content: Text(
          'Pratinjau untuk file ini belum tersedia, silakan unduh terlebih dahulu.',
        ),
      ),
    );
  }

  // ─────────────────────────────────── Build ───────────────────────────────────

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final double w = MediaQuery.of(context).size.width;
    final bool showSidebar = w >= _sidebarBreakpoint;

    final Widget bodyContent = Column(
      children: [
        AdminHeader(title: 'Riwayat Tugas Staff', showSidebar: showSidebar),
        Expanded(
          child: StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
            stream: _firestore.collection('penugasan').snapshots(),
            builder: (context, aSnap) {
              if (aSnap.hasError) {
                return Center(child: Text('Gagal memuat data: ${aSnap.error}'));
              }
              if (!aSnap.hasData) {
                return const Center(child: CircularProgressIndicator());
              }

              return StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
                stream: _firestore.collection('tugas').snapshots(),
                builder: (context, tSnap) {
                  if (tSnap.hasError) {
                    return Center(
                      child: Text('Gagal memuat tugas: ${tSnap.error}'),
                    );
                  }
                  if (!tSnap.hasData) {
                    return const Center(child: CircularProgressIndicator());
                  }

                  return StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
                    stream: _firestore.collection('users').snapshots(),
                    builder: (context, uSnap) {
                      if (uSnap.hasError) {
                        return Center(
                          child: Text('Gagal memuat user: ${uSnap.error}'),
                        );
                      }
                      if (!uSnap.hasData) {
                        return const Center(child: CircularProgressIndicator());
                      }

                      final tugas = {
                        for (final d in tSnap.data!.docs) d.id: d.data(),
                      };
                      final data = _buildHistory(
                        aSnap.data!.docs,
                        tugas,
                        uSnap.data!.docs,
                      );
                      return _buildMainLayout(data, showSidebar);
                    },
                  );
                },
              );
            },
          ),
        ),
      ],
    );

    return Scaffold(
      backgroundColor: background,
      drawer: showSidebar
          ? null
          : const AdminSidebar(currentIndex: _sidebarIndex, isDrawer: true),
      body: showSidebar
          ? Row(
              children: [
                const AdminSidebar(currentIndex: _sidebarIndex),
                Expanded(child: bodyContent),
              ],
            )
          : bodyContent,
    );
  }

  Widget _buildMainLayout(List<Map<String, dynamic>> data, bool showSidebar) {
    final q = pencarian.toLowerCase().trim();

    // Daftar tahun yang tersedia dari data (terbaru di atas).
    final years = <int>{DateTime.now().year};
    for (final t in data) {
      final d = t['selesai'] as DateTime?;
      if (d != null) years.add(d.year);
    }
    if (_selectedYear != 0) years.add(_selectedYear);
    final yearList = years.toList()..sort((a, b) => b.compareTo(a));

    // 1) Filter periode (bulan & tahun) -> dipakai juga untuk ringkasan.
    final byPeriod = data.where((t) {
      if (!_periodActive) return true;
      final d = t['selesai'] as DateTime?;
      if (d == null) return false;
      if (_selectedMonth != 0 && d.month != _selectedMonth) return false;
      if (_selectedYear != 0 && d.year != _selectedYear) return false;
      return true;
    }).toList();

    // 2) Filter pencarian di atas hasil periode.
    final filtered = byPeriod.where((t) {
      return q.isEmpty ||
          (t['staff'] as String).toLowerCase().contains(q) ||
          (t['judul'] as String).toLowerCase().contains(q);
    }).toList();

    final pages = math.max(1, (filtered.length / _perPage).ceil());
    final pg = page.clamp(0, pages - 1);
    final shown = filtered.skip(pg * _perPage).take(_perPage).toList();

    return SingleChildScrollView(
      padding: EdgeInsets.all(showSidebar ? 20 : 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _summary(byPeriod, showSidebar),
          const SizedBox(height: 16),
          _filterBar(showSidebar, yearList),
          const SizedBox(height: 16),
          if (showSidebar)
            _tableCard(filtered, shown, pg, pages)
          else
            _mobileList(filtered),
        ],
      ),
    );
  }

  Widget _summary(List<Map<String, dynamic>> base, bool wide) {
    int n(String p) => base
        .where(
          (t) => (t['prioritas'] as String).toLowerCase() == p.toLowerCase(),
        )
        .length;

    Widget _statCard(String label, int value, IconData icon, Color color) {
      return Container(
        padding: const EdgeInsets.fromLTRB(12, 12, 12, 10),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(16),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withOpacity(0.04),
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
                    color: color.withOpacity(0.12),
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
            // Label boleh turun ke baris kedua, tidak dipotong.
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

    final cards = <Widget>[
      _statCard('Total Selesai', base.length, Icons.description_rounded, blue),
      _statCard(
        'Prioritas Tinggi',
        n('Tinggi'),
        Icons.local_fire_department_rounded,
        _prioColor('Tinggi'),
      ),
      _statCard(
        'Prioritas Sedang',
        n('Sedang'),
        Icons.event_note_rounded,
        _prioColor('Sedang'),
      ),
      _statCard(
        'Prioritas Rendah',
        n('Rendah'),
        Icons.check_circle_rounded,
        _prioColor('Rendah'),
      ),
    ];

    if (wide) {
      return IntrinsicHeight(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (var i = 0; i < cards.length; i++) ...[
              if (i > 0) const SizedBox(width: 10),
              Expanded(child: cards[i]),
            ],
          ],
        ),
      );
    }

    // Mobile: 2 x 2 supaya angka dan label tetap terbaca.
    return Column(
      children: [
        IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(child: cards[0]),
              const SizedBox(width: 10),
              Expanded(child: cards[1]),
            ],
          ),
        ),
        const SizedBox(height: 10),
        IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(child: cards[2]),
              const SizedBox(width: 10),
              Expanded(child: cards[3]),
            ],
          ),
        ),
      ],
    );
  }

  // ───────────────────────── Pencarian + Filter Periode ─────────────────────────

  Widget _searchBar() {
    return Container(
      height: 48,
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.05),
            blurRadius: 10,
            offset: const Offset(0, 3),
          ),
        ],
      ),
      child: TextField(
        onChanged: (v) => setState(() {
          pencarian = v;
          page = 0;
        }),
        textInputAction: TextInputAction.search,
        decoration: InputDecoration(
          hintText: 'Cari nama staff atau judul tugas...',
          hintStyle: TextStyle(
            color: Colors.grey.shade500,
            fontSize: AppTypography.body,
          ),
          prefixIcon: const Icon(Icons.search_rounded, color: blue),
          border: InputBorder.none,
          contentPadding: const EdgeInsets.symmetric(vertical: 14),
        ),
      ),
    );
  }

  Widget _periodDropdown({
    required int value,
    required List<DropdownMenuItem<int>> items,
    required ValueChanged<int> onChanged,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.05),
            blurRadius: 10,
            offset: const Offset(0, 3),
          ),
        ],
      ),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<int>(
          value: value,
          isExpanded: true,
          icon: const Icon(Icons.arrow_drop_down, color: blue),
          style: const TextStyle(
            fontSize: AppTypography.body,
            fontWeight: FontWeight.w600,
            color: navy,
          ),
          items: items,
          onChanged: (v) {
            if (v != null) onChanged(v);
          },
        ),
      ),
    );
  }

  void _showMonthYearPicker() {
    int tempYear = _selectedYear != 0 ? _selectedYear : DateTime.now().year;
    int tempMonth = _selectedMonth != 0 ? _selectedMonth : DateTime.now().month;

    showDialog(
      context: context,
      builder: (BuildContext dialogContext) {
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
                    icon: const Icon(Icons.chevron_left, color: blue),
                    onPressed: () {
                      setDialogState(() {
                        tempYear--;
                      });
                    },
                  ),
                  Text(
                    "$tempYear",
                    style: const TextStyle(
                      fontWeight: FontWeight.bold,
                      fontSize: 18,
                      color: navy,
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.chevron_right, color: blue),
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
                    childAspectRatio: 2.0,
                    crossAxisSpacing: 8,
                    mainAxisSpacing: 8,
                  ),
                  itemBuilder: (context, index) {
                    final isSelected = (index + 1) == tempMonth;
                    return InkWell(
                      onTap: () {
                        setDialogState(() {
                          tempMonth = index + 1;
                        });
                      },
                      borderRadius: BorderRadius.circular(10),
                      child: Container(
                        decoration: BoxDecoration(
                          color: isSelected ? blue : Colors.grey.shade100,
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(
                            color: isSelected ? blue : Colors.transparent,
                          ),
                        ),
                        alignment: Alignment.center,
                        child: Text(
                          _monthNames[index].substring(0, 3),
                          style: TextStyle(
                            fontWeight: FontWeight.bold,
                            fontSize: 13,
                            color: isSelected ? Colors.white : navy,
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
                    setState(() {
                      _selectedMonth = 0;
                      _selectedYear = 0;
                      page = 0;
                    });
                    Navigator.pop(dialogContext);
                  },
                  child: const Text(
                    "Semua Periode",
                    style: TextStyle(color: Colors.grey),
                  ),
                ),
                ElevatedButton(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: blue,
                    foregroundColor: Colors.white,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                  ),
                  onPressed: () {
                    setState(() {
                      _selectedYear = tempYear;
                      _selectedMonth = tempMonth;
                      page = 0;
                    });
                    Navigator.pop(dialogContext);
                  },
                  child: const Text(
                    "Terapkan",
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

  Widget _filterBar(bool wide, List<int> yearList) {
    String currentPeriodLabel = "Semua Periode";
    if (_selectedMonth != 0 && _selectedYear != 0) {
      currentPeriodLabel =
          "${_monthNames[_selectedMonth - 1].substring(0, 3)} $_selectedYear";
    } else if (_selectedMonth != 0) {
      currentPeriodLabel = _monthNames[_selectedMonth - 1];
    } else if (_selectedYear != 0) {
      currentPeriodLabel = "$_selectedYear";
    }

    final calendarPickerButton = InkWell(
      onTap: _showMonthYearPicker,
      borderRadius: BorderRadius.circular(16),
      child: Container(
        height: 48,
        padding: const EdgeInsets.symmetric(horizontal: 14),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: Colors.transparent),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withOpacity(0.05),
              blurRadius: 10,
              offset: const Offset(0, 3),
            ),
          ],
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.calendar_month_rounded, size: 18, color: blue),
            const SizedBox(width: 8),
            Text(
              currentPeriodLabel,
              style: const TextStyle(
                fontSize: AppTypography.body,
                fontWeight: FontWeight.w600,
                color: navy,
              ),
            ),
            const SizedBox(width: 4),
            const Icon(Icons.arrow_drop_down, color: blue),
          ],
        ),
      ),
    );

    if (wide) {
      return Row(
        children: [
          Expanded(child: _searchBar()),
          const SizedBox(width: 12),
          calendarPickerButton,
        ],
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _searchBar(),
        const SizedBox(height: 10),
        calendarPickerButton,
      ],
    );
  }

  Widget _tableCard(
    List<Map<String, dynamic>> all,
    List<Map<String, dynamic>> shown,
    int pg,
    int pages,
  ) {
    Widget head(String t, int flex) => Expanded(
      flex: flex,
      child: Text(
        t,
        style: TextStyle(
          fontSize: AppTypography.small,
          fontWeight: FontWeight.w700,
          color: Colors.grey.shade700,
        ),
      ),
    );

    return Container(
      decoration: _card(),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(18, 18, 18, 12),
            child: Row(
              children: [
                const Expanded(
                  child: Text(
                    'Riwayat Tugas',
                    style: TextStyle(
                      fontSize: AppTypography.section,
                      fontWeight: FontWeight.bold,
                      color: navy,
                    ),
                  ),
                ),
                _pill(_periodLabel, blue, Icons.calendar_month_rounded),
              ],
            ),
          ),
          Container(
            margin: const EdgeInsets.symmetric(horizontal: 12),
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 12),
            decoration: BoxDecoration(
              color: const Color(0xFFF1F5F9),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Row(
              children: [
                head('No', 5),
                head('Nama Staff', 22),
                head('Judul Tugas', 20),
                head('Prioritas', 12),
                head('Tanggal Mulai', 12),
                head('Tanggal Selesai', 12),
                head('Status', 10),
                head('Aksi', 7),
              ],
            ),
          ),
          if (shown.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 40),
              child: Center(
                child: Text('Tidak ada riwayat tugas selesai pada periode ini'),
              ),
            )
          else
            for (var i = 0; i < shown.length; i++)
              _tableRow(shown[i], pg * _perPage + i + 1),
          // Pager di tengah, hanya "1/1".
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 14),
            child: Center(child: _pager(pg, pages)),
          ),
        ],
      ),
    );
  }

  Future<void> _deleteRiwayatAssignment(String penugasanId) async {
    final db = FirebaseFirestore.instance;
    final penRef = db.collection('penugasan').doc(penugasanId);

    for (final sub in const [
      'riwayat_status',
      'riwayat_revisi',
      'riwayat_pengumpulan',
    ]) {
      final subSnap = await penRef.collection(sub).get();
      for (final doc in subSnap.docs) {
        try {
          await doc.reference.delete();
        } catch (_) {}
      }
    }

    try {
      final kendalaSnap = await db
          .collection('laporan_kendala')
          .where('penugasan_id', isEqualTo: penugasanId)
          .get();
      for (final kDoc in kendalaSnap.docs) {
        final riwayatSnap = await kDoc.reference.collection('riwayat').get();
        for (final rDoc in riwayatSnap.docs) {
          try {
            await rDoc.reference.delete();
          } catch (_) {}
        }
        try {
          await kDoc.reference.delete();
        } catch (_) {}
      }
    } catch (_) {}

    await penRef.delete();
  }

  Future<void> _confirmDeleteRiwayat(Map<String, dynamic> t) async {
    final penugasanId = _s(t['id']);
    if (penugasanId.isEmpty) return;
    final judul = _s(t['judul']).isEmpty ? 'Tugas ini' : _s(t['judul']);
    final staff = _s(t['staff']).isEmpty ? 'Staff' : _s(t['staff']);

    final confirm = await showDialog<bool>(
      context: context,
      builder: (dialogCtx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: const Text('Hapus Riwayat Tugas?'),
        content: Text(
          'Riwayat tugas "$judul" untuk $staff akan dihapus permanen.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogCtx, false),
            child: const Text('Batal'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(dialogCtx, true),
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.redAccent,
              foregroundColor: Colors.white,
              elevation: 0,
            ),
            child: const Text('Hapus'),
          ),
        ],
      ),
    );

    if (confirm != true || !mounted) return;

    try {
      await _deleteRiwayatAssignment(penugasanId);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Riwayat tugas berhasil dihapus'),
          backgroundColor: Color(0xFF16A34A),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Gagal menghapus riwayat tugas: $e'),
          backgroundColor: Colors.redAccent,
        ),
      );
    }
  }

  Widget _tableRow(Map<String, dynamic> t, int no) {
    return InkWell(
      onTap: () => _showDetailPopup(t),
      onLongPress: () => _confirmDeleteRiwayat(t),
      onSecondaryTap: () => _confirmDeleteRiwayat(t),
      child: Container(
        margin: const EdgeInsets.symmetric(horizontal: 12),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 11),
        decoration: BoxDecoration(
          border: Border(bottom: BorderSide(color: Colors.grey.shade200)),
        ),
        child: Row(
          children: [
            Expanded(
              flex: 5,
              child: Text(
                '$no',
                style: const TextStyle(fontSize: AppTypography.small),
              ),
            ),
            Expanded(
              flex: 22,
              child: Row(
                children: [
                  _avatar(18, t['foto'] as String),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          t['staff'] as String,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontWeight: FontWeight.w700,
                            fontSize: AppTypography.small,
                            color: navy,
                          ),
                        ),
                        Text(
                          t['jabatan'] as String,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: AppTypography.caption,
                            color: Colors.grey.shade500,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            Expanded(
              flex: 20,
              child: Padding(
                padding: const EdgeInsets.only(right: 10),
                child: Text(
                  t['judul'] as String,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: AppTypography.small),
                ),
              ),
            ),
            Expanded(
              flex: 12,
              child: Align(
                alignment: Alignment.centerLeft,
                child: _prioPill(t['prioritas'] as String),
              ),
            ),
            Expanded(
              flex: 12,
              child: Text(
                _fmt(t['mulai'] as DateTime?),
                style: const TextStyle(fontSize: AppTypography.small),
              ),
            ),
            Expanded(
              flex: 12,
              child: Text(
                _fmt(t['selesai'] as DateTime?),
                style: const TextStyle(fontSize: AppTypography.small),
              ),
            ),
            Expanded(
              flex: 10,
              child: Align(
                alignment: Alignment.centerLeft,
                child: _donePill(
                  _s(t['status_akhir']) == 'dihentikan'
                      ? 'Dihentikan'
                      : 'Selesai',
                ),
              ),
            ),
            Expanded(
              flex: 7,
              child: Align(
                alignment: Alignment.centerLeft,
                child: IconButton(
                  tooltip: 'Hapus riwayat',
                  onPressed: () => _confirmDeleteRiwayat(t),
                  icon: const Icon(
                    Icons.delete_outline_rounded,
                    color: Colors.redAccent,
                    size: 20,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _pager(int pg, int pages) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      IconButton(
        onPressed: pg > 0 ? () => setState(() => page = pg - 1) : null,
        icon: const Icon(Icons.chevron_left),
      ),
      Text(
        '${pg + 1}/$pages',
        style: const TextStyle(fontWeight: FontWeight.bold, color: navy),
      ),
      IconButton(
        onPressed: pg < pages - 1 ? () => setState(() => page = pg + 1) : null,
        icon: const Icon(Icons.chevron_right),
      ),
    ],
  );

  Widget _mobileList(List<Map<String, dynamic>> list) {
    if (list.isEmpty) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 40),
        child: Center(child: Text('Tidak ada riwayat tugas pada periode ini')),
      );
    }
    return Column(
      children: list
          .map(
            (t) => Container(
              margin: const EdgeInsets.only(bottom: 12),
              decoration: _card(),
              child: InkWell(
                borderRadius: BorderRadius.circular(16),
                onTap: () => _showDetailPopup(t),
                onLongPress: () => _confirmDeleteRiwayat(t),
                onSecondaryTap: () => _confirmDeleteRiwayat(t),
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: Row(
                    children: [
                      _avatar(22, t['foto'] as String),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              t['judul'] as String,
                              style: const TextStyle(
                                fontSize: AppTypography.body,
                                fontWeight: FontWeight.bold,
                                color: navy,
                              ),
                            ),
                            const SizedBox(height: 3),
                            Text(
                              '${t['staff']} • ${t['jabatan']}',
                              style: TextStyle(
                                fontSize: AppTypography.small,
                                color: Colors.grey.shade600,
                              ),
                            ),
                            Text(
                              _fmt(t['selesai'] as DateTime?),
                              style: TextStyle(
                                fontSize: AppTypography.small,
                                color: Colors.grey.shade500,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      _donePill(
                        _s(t['status_akhir']) == 'dihentikan'
                            ? 'Dihentikan'
                            : 'Selesai',
                      ),
                      const SizedBox(width: 4),
                      IconButton(
                        tooltip: 'Hapus riwayat',
                        onPressed: () => _confirmDeleteRiwayat(t),
                        icon: const Icon(
                          Icons.delete_outline_rounded,
                          color: Colors.redAccent,
                          size: 20,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          )
          .toList(),
    );
  }

  // ─────────────────────────── Pop-up Dialog Detail ───────────────────────────

  void _showDetailPopup(Map<String, dynamic> t) {
    final future = _loadExtra(t);
    showDialog(
      context: context,
      builder: (ctx) => Dialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        clipBehavior: Clip.antiAlias,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: 560,
            maxHeight: MediaQuery.of(ctx).size.height * 0.9,
          ),
          child: FutureBuilder<Map<String, List<Map<String, dynamic>>>>(
            future: future,
            builder: (c, snap) {
              final loading = snap.connectionState != ConnectionState.done;
              final extra =
                  snap.data ??
                  <String, List<Map<String, dynamic>>>{
                    'sub': <Map<String, dynamic>>[],
                    'kendala': <Map<String, dynamic>>[],
                  };
              return Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 16, 12, 12),
                    child: Row(
                      children: [
                        const Expanded(
                          child: Text(
                            'Detail Tugas',
                            style: TextStyle(
                              fontSize: AppTypography.section,
                              fontWeight: FontWeight.bold,
                              color: navy,
                            ),
                          ),
                        ),
                        IconButton(
                          onPressed: () => Navigator.pop(ctx),
                          icon: const Icon(Icons.close),
                        ),
                      ],
                    ),
                  ),
                  if (loading)
                    const LinearProgressIndicator(minHeight: 2)
                  else
                    const Divider(height: 1),
                  Flexible(
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.all(20),
                      child: _detailContent(ctx, t, extra),
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  Widget _sectionTitle(String s) => Padding(
    padding: const EdgeInsets.only(bottom: 8),
    child: Text(
      s,
      style: const TextStyle(
        fontSize: AppTypography.body,
        fontWeight: FontWeight.bold,
        color: navy,
      ),
    ),
  );

  Widget _detailContent(
    BuildContext ctx,
    Map<String, dynamic> t,
    Map<String, List<Map<String, dynamic>>> extra,
  ) {
    final DateTime? tglMulai = t['mulai'] as DateTime?;
    final DateTime? tglSelesai = t['selesai'] as DateTime?;
    final files = List<Map<String, dynamic>>.from(t['files'] as List);
    final events = _buildTimeline(t, extra);
    final rekap = events
        .where(
          (e) =>
              e.label == 'Revisi' ||
              e.label == 'Terkendala' ||
              e.label == 'Kendala Ditolak',
        )
        .toList();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Judul (tanpa label "Selesai" di kiri atas).
        Text(
          t['judul'] as String,
          style: const TextStyle(
            fontSize: AppTypography.subtitle,
            fontWeight: FontWeight.bold,
            color: navy,
          ),
        ),
        const SizedBox(height: 14),
        Row(
          children: [
            _avatar(20, t['foto'] as String),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    t['jabatan'] as String,
                    style: TextStyle(
                      fontSize: AppTypography.small,
                      color: Colors.grey.shade600,
                    ),
                  ),
                  Text(
                    t['staff'] as String,
                    style: const TextStyle(
                      fontWeight: FontWeight.bold,
                      fontSize: AppTypography.body,
                      color: navy,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            const Icon(Icons.assignment_ind_rounded, size: 15, color: blue),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                'Diberikan oleh: ${t['atasan']}',
                style: const TextStyle(fontSize: AppTypography.small),
              ),
            ),
          ],
        ),
        const SizedBox(height: 6),
        Row(
          children: [
            const Icon(Icons.calendar_today_rounded, size: 15, color: blue),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                '${_fmt(tglMulai)} – ${_fmt(tglSelesai)}',
                style: const TextStyle(fontSize: AppTypography.small),
              ),
            ),
          ],
        ),
        const Divider(height: 28),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _sectionTitle('Prioritas'),
                  _prioPill(t['prioritas'] as String),
                ],
              ),
            ),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _sectionTitle('Status'),
                  _donePill(
                    _s(t['status_akhir']) == 'dihentikan'
                        ? 'Dihentikan'
                        : 'Selesai',
                  ),
                ],
              ),
            ),
          ],
        ),
        const Divider(height: 28),
        _sectionTitle('Deskripsi Tugas'),
        Text(
          t['deskripsi'] as String,
          style: TextStyle(
            fontSize: AppTypography.small,
            height: 1.4,
            color: Colors.grey.shade700,
          ),
        ),
        const Divider(height: 28),
        _sectionTitle('Lampiran Hasil Pekerjaan'),
        if (files.isEmpty)
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: const Color(0xFFEAF3FC),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Text(
              'Tidak ada lampiran hasil pekerjaan.',
              style: TextStyle(
                fontSize: AppTypography.small,
                color: Colors.grey.shade600,
              ),
            ),
          )
        else
          for (final f in files) _fileCard(ctx, f, t),
        const Divider(height: 28),
        _sectionTitle('Riwayat Pengumpulan & Revisi Berpasangan'),
        _pairedHistory(ctx, t, extra),
        const Divider(height: 28),
        _sectionTitle('Riwayat Kendala & Solusi'),
        _issueHistory(extra),
        const Divider(height: 28),
        _sectionTitle('Rekap Revisi & Kendala'),
        _rekapSection(rekap),
        const Divider(height: 28),
        _sectionTitle('Riwayat Status'),
        const SizedBox(height: 4),
        for (var i = 0; i < events.length; i++)
          _timelineRow(events[i], isLast: i == events.length - 1),
      ],
    );
  }

  Widget _historyFile(
    String label,
    String name, {
    Future<String> Function()? getUrl,
  }) {
    if (name.trim().isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Row(
        children: [
          const Icon(Icons.attach_file, size: 17, color: blue),
          const SizedBox(width: 6),
          Expanded(
            child: Text('$label: $name', style: const TextStyle(fontSize: 12)),
          ),
          if (getUrl != null)
            IconButton(
              tooltip: 'Buka lampiran',
              icon: const Icon(Icons.visibility_outlined, color: blue),
              onPressed: () async {
                try {
                  final url = await getUrl();
                  if (!mounted) return;
                  await _previewFile(context, {'url': url}, name);
                } catch (e) {
                  if (mounted)
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(content: Text('Gagal membuka lampiran: $e')),
                    );
                }
              },
            ),
        ],
      ),
    );
  }

  Widget _historyCard(String title, List<Widget> children) => Container(
    width: double.infinity,
    margin: const EdgeInsets.only(bottom: 10),
    padding: const EdgeInsets.all(12),
    decoration: BoxDecoration(
      color: const Color(0xFFF1F6FC),
      borderRadius: BorderRadius.circular(12),
      border: Border.all(color: const Color(0xFFD8E7F5)),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title,
          style: const TextStyle(fontWeight: FontWeight.bold, color: navy),
        ),
        const SizedBox(height: 8),
        ...children,
      ],
    ),
  );

  Widget _pairedHistory(
    BuildContext ctx,
    Map<String, dynamic> task,
    Map<String, List<Map<String, dynamic>>> extra,
  ) {
    final submissions = (extra['pengumpulan'] ?? [])
        .where((e) => !e.containsKey('_error'))
        .toList();
    final revisions = (extra['revisi'] ?? [])
        .where((e) => !e.containsKey('_error'))
        .toList();
    final assignmentId = _s(task['id']);
    if (submissions.isEmpty && revisions.isEmpty) {
      final errors = [...?extra['pengumpulan'], ...?extra['revisi']]
          .where((e) => e.containsKey('_error'))
          .map((e) => _s(e['_error']))
          .toList();
      return Text(
        errors.isNotEmpty
            ? 'Riwayat tidak dapat dimuat: ${errors.join('; ')}'
            : 'Belum ada data riwayat pengumpulan dan revisi.',
      );
    }
    final first = submissions.where((s) => _s(s['revisi_id']).isEmpty).toList();
    final used = <String>{};
    final widgets = <Widget>[];
    for (final s in first) {
      used.add(_s(s['_id']));
      widgets.add(
        _historyCard('Pengumpulan Awal', [
          Text(_s(s['keterangan']), style: const TextStyle(fontSize: 12)),
          _historyFile(
            'Hasil Staff',
            _s(s['file_nama']),
            getUrl: _s(s['file_path']).isNotEmpty
                ? () => _storage.ambilLinkRiwayat(assignmentId, _s(s['_id']))
                : null,
          ),
        ]),
      );
    }
    for (var i = 0; i < revisions.length; i++) {
      final r = revisions[i];
      final rid = _s(r['_id']);
      final linked = submissions
          .where(
            (s) =>
                _s(s['revisi_id']) == rid ||
                (_s(r['hasil_pengumpulan_id']).isNotEmpty &&
                    _s(s['_id']) == _s(r['hasil_pengumpulan_id'])),
          )
          .toList();
      used.addAll(linked.map((s) => _s(s['_id'])));
      widgets.add(
        _historyCard('Revisi ke-${i + 1}', [
          const Text(
            'Instruksi Atasan',
            style: TextStyle(fontWeight: FontWeight.w600, fontSize: 12),
          ),
          Text(
            _s(r['catatan_atasan']).isEmpty ? '-' : _s(r['catatan_atasan']),
            style: const TextStyle(fontSize: 12),
          ),
          // URL historis membutuhkan dukungan Edge Function untuk revisionId.
          _historyFile('Lampiran Atasan', _s(r['file_revisi_nama'])),
          const Divider(height: 18),
          const Text(
            'Hasil Perbaikan Staff',
            style: TextStyle(fontWeight: FontWeight.w600, fontSize: 12),
          ),
          if (linked.isEmpty)
            const Text(
              'Belum ada hasil perbaikan.',
              style: TextStyle(fontSize: 12),
            ),
          for (final s in linked) ...[
            Text(_s(s['keterangan']), style: const TextStyle(fontSize: 12)),
            _historyFile(
              'File Perbaikan',
              _s(s['file_nama']),
              getUrl: _s(s['file_path']).isNotEmpty
                  ? () => _storage.ambilLinkRiwayat(assignmentId, _s(s['_id']))
                  : null,
            ),
          ],
        ]),
      );
    }
    final orphan = submissions
        .where((s) => !used.contains(_s(s['_id'])))
        .toList();
    for (final s in orphan) {
      widgets.add(
        _historyCard('Pengumpulan Lama (belum terhubung ke revisi)', [
          Text(_s(s['keterangan']), style: const TextStyle(fontSize: 12)),
          _historyFile(
            'File Staff',
            _s(s['file_nama']),
            getUrl: _s(s['file_path']).isNotEmpty
                ? () => _storage.ambilLinkRiwayat(assignmentId, _s(s['_id']))
                : null,
          ),
        ]),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: widgets,
    );
  }

  Widget _issueHistory(Map<String, List<Map<String, dynamic>>> extra) {
    final issues = extra['kendala'] ?? [];
    if (issues.isEmpty) return const Text('Tidak ada laporan kendala.');
    return Column(
      children: [
        for (var i = 0; i < issues.length; i++)
          Builder(
            builder: (context) {
              final k = issues[i];
              final statusRaw = _s(k['status']);
              final isDitolak =
                  statusRaw.toLowerCase() == 'ditolak' ||
                  _s(k['alasan_penolakan']).isNotEmpty;
              return _historyCard(
                'Laporan Kendala ${i + 1} (${_statusKendalaLabel(statusRaw)})',
                [
                  Text(
                    'Kendala: ${_s(k['deskripsi'])}',
                    style: const TextStyle(fontSize: 12),
                  ),
                  Text(
                    'Dampak: ${_s(k['dampak'])}',
                    style: const TextStyle(fontSize: 12),
                  ),
                  if (isDitolak)
                    Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: Text(
                        'Alasan Penolakan Atasan: ${_s(k['alasan_penolakan']).isEmpty ? '-' : _s(k['alasan_penolakan'])}',
                        style: const TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: Color(0xFFB42318),
                        ),
                      ),
                    )
                  else
                    Text(
                      'Solusi Atasan: ${_s(k['solusi']).isEmpty ? '-' : _s(k['solusi'])}',
                      style: const TextStyle(fontSize: 12),
                    ),
                  _historyFile(
                    'Bukti Kendala',
                    _s(k['bukti_path']).split('/').last,
                  ),
                  _historyFile(
                    'Lampiran Solusi',
                    _s(k['solusi_file_path']).split('/').last,
                    getUrl: _s(k['solusi_file_path']).isNotEmpty
                        ? () => _storage.ambilLinkSolusi(_s(k['_id']))
                        : null,
                  ),
                  for (final h
                      in (k['_riwayat'] is List
                          ? k['_riwayat'] as List
                          : const []))
                    if (h is Map) ...[
                      const Divider(height: 18),
                      Text(
                        'Kendala sebelumnya: ${_s(h['deskripsi_sebelumnya'])}',
                        style: const TextStyle(fontSize: 12),
                      ),
                      Text(
                        'Solusi sebelumnya: ${_s(h['solusi_sebelumnya'])}',
                        style: const TextStyle(fontSize: 12),
                      ),
                      Text(
                        'Tanggapan Staff: ${_s(h['feedback'])}',
                        style: const TextStyle(fontSize: 12),
                      ),
                      _historyFile(
                        'Lampiran solusi sebelumnya',
                        _s(h['solusi_file_path']).split('/').last,
                      ),
                    ],
                ],
              );
            },
          ),
      ],
    );
  }

  Widget _fileCard(
    BuildContext ctx,
    Map<String, dynamic> f,
    Map<String, dynamic> item,
  ) {
    final name = _fileName(f, item);
    final ext = _extOf(name);
    final info = _s(f['b64']).isNotEmpty
        ? '${ext.toUpperCase()} • ${_fmtSize(_s(f['b64']).length * 3 ~/ 4)}'
        : ext.toUpperCase();

    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: const Color(0xFFEAF3FC),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: sky.withOpacity(.15),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Icon(
              _isImageExt(ext)
                  ? Icons.image_rounded
                  : Icons.description_rounded,
              color: blue,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  name,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: AppTypography.small,
                    fontWeight: FontWeight.w600,
                    color: navy,
                  ),
                ),
                Text(
                  info,
                  style: TextStyle(
                    fontSize: AppTypography.caption,
                    color: Colors.grey.shade500,
                  ),
                ),
              ],
            ),
          ),
          IconButton(
            tooltip: 'Lihat',
            onPressed: () => _previewFile(ctx, f, name),
            icon: const Icon(Icons.visibility_rounded, color: blue),
          ),
          IconButton(
            tooltip: 'Unduh',
            onPressed: () => _downloadFile(ctx, f, name),
            icon: const Icon(Icons.download_rounded, color: blue),
          ),
        ],
      ),
    );
  }

  Widget _rekapSection(List<_Ev> rekap) {
    final jmlRevisi = rekap.where((e) => e.label == 'Revisi').length;
    final jmlKendala = rekap.where((e) => e.label == 'Terkendala').length;
    final jmlDitolak = rekap.where((e) => e.label == 'Kendala Ditolak').length;

    if (rekap.isEmpty) {
      return Container(
        width: double.infinity,
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: Colors.green.shade50,
          borderRadius: BorderRadius.circular(12),
        ),
        child: Row(
          children: [
            Icon(
              Icons.verified_rounded,
              size: 18,
              color: Colors.green.shade700,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                'Tidak ada revisi maupun kendala selama pengerjaan.',
                style: TextStyle(
                  fontSize: AppTypography.small,
                  color: Colors.green.shade800,
                ),
              ),
            ),
          ],
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 6,
          children: [
            _pill(
              'Revisi: $jmlRevisi kali',
              _evColor('Revisi'),
              _evIcon('Revisi'),
            ),
            _pill(
              'Kendala: $jmlKendala kali',
              _evColor('Terkendala'),
              _evIcon('Terkendala'),
            ),
            if (jmlDitolak > 0)
              _pill(
                'Ditolak: $jmlDitolak kali',
                _evColor('Kendala Ditolak'),
                _evIcon('Kendala Ditolak'),
              ),
          ],
        ),
        const SizedBox(height: 10),
        for (final e in rekap)
          Container(
            width: double.infinity,
            margin: const EdgeInsets.only(bottom: 8),
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: _evColor(e.label).withOpacity(.07),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: _evColor(e.label).withOpacity(.25)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    _pill(e.label, _evColor(e.label), _evIcon(e.label)),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        _fmtDT(e.time),
                        style: TextStyle(
                          fontSize: AppTypography.caption,
                          color: Colors.grey.shade600,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Text(
                  e.note.isEmpty ? 'Tanpa catatan.' : e.note,
                  style: TextStyle(
                    fontSize: AppTypography.small,
                    height: 1.4,
                    color: Colors.grey.shade800,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  e.label == 'Revisi'
                      ? 'Diminta oleh: ${e.actor}'
                      : e.label == 'Kendala Ditolak'
                      ? 'Ditolak oleh: ${e.actor}'
                      : 'Dilaporkan oleh: ${e.actor}',
                  style: TextStyle(
                    fontSize: AppTypography.caption,
                    color: Colors.grey.shade600,
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }

  Widget _timelineRow(_Ev e, {required bool isLast}) {
    final color = _evColor(e.label);
    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Column(
            children: [
              Icon(_evIcon(e.label), size: 20, color: color),
              if (!isLast)
                Expanded(
                  child: Container(
                    width: 2,
                    margin: const EdgeInsets.symmetric(vertical: 2),
                    color: color.withOpacity(.25),
                  ),
                ),
            ],
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.only(bottom: 16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    e.label == 'Disetujui' ? 'Disetujui (Di-ACC)' : e.label,
                    style: TextStyle(
                      fontSize: AppTypography.small,
                      fontWeight: FontWeight.w700,
                      color: color,
                    ),
                  ),
                  Text(
                    _fmtDT(e.time),
                    style: TextStyle(
                      fontSize: AppTypography.caption,
                      color: Colors.grey.shade700,
                    ),
                  ),
                  Text(
                    'Oleh: ${e.actor}',
                    style: TextStyle(
                      fontSize: AppTypography.caption,
                      color: Colors.grey.shade500,
                    ),
                  ),
                  if (e.note.isNotEmpty) ...[
                    const SizedBox(height: 4),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(
                        color: color.withOpacity(.07),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Text(
                        e.note,
                        style: TextStyle(
                          fontSize: AppTypography.small,
                          height: 1.35,
                          color: Colors.grey.shade800,
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
