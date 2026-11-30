import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart' show kIsWeb;

import 'package:file_picker/file_picker.dart';
import 'dart:typed_data';
import 'package:http/http.dart' as http;
import '../services/staff_admin_api.dart';
import '../services/supabase_storage_service.dart';
import '../widgets/simtas_file_preview_page.dart';
import '../services/penugasan_workflow.dart';
import '../pages/admin/riwayat_tugas_staff.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import '../theme/app_theme.dart';
import 'package:geolocator/geolocator.dart';
import 'package:url_launcher/url_launcher.dart';
import '../pages/admin/admin_sidebar.dart';
import '../widgets/admin_header.dart';
import 'location_picker_page.dart';
import 'tugas_staff_data.dart';

class DetailTugasAdminPage extends StatefulWidget {
  final String? tugasId;
  final bool modeLihat;
  const DetailTugasAdminPage({super.key, this.tugasId, this.modeLihat = false});
  @override
  State<DetailTugasAdminPage> createState() => _DetailTugasAdminPageState();
}

class _DetailTugasAdminPageState extends State<DetailTugasAdminPage> {
  static const Color biruTua = AppPalette.navy;
  static const Color biruSedang = AppPalette.blue;
  static const Color cyan = AppPalette.sky;
  static const Color latarAbu = AppPalette.background;
  static const int _sidebarIndex = 2; // posisi menu Kelola Tugas di sidebar
  static const Color abuBorder = Color(0xFFE1E5F0);

  // Batas tugas aktif per staff: maksimal 5 tugas aktif dalam satu waktu.
  static const int _maxActiveTugas = 5;

  static const List<String> _namaBulanList = [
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
  final FirebaseAuth _auth = FirebaseAuth.instance;
  final SupabaseStorageService _storage = SupabaseStorageService();
  final _formKey = GlobalKey<FormState>();
  final _judulController = TextEditingController();
  final _deskripsiController = TextEditingController();
  final _tempatController = TextEditingController();
  final _staffSearchController = TextEditingController();

  DateTime? _tanggalMulai;
  TimeOfDay? _jamMulai;
  DateTime? _tanggalSelesai;
  TimeOfDay? _jamSelesai;
  double? _latitude;
  double? _longitude;
  String _prioritas = 'sedang';

  List<Map<String, dynamic>> _daftarStaff = [];
  final Set<String> _stafDipilih = {};
  final Map<String, String> _namaStaff = {};

  // Data seluruh tugas & penugasan lain untuk pengecekan bentrok jadwal staff.
  Map<String, Map<String, dynamic>> _allTugasMap = {};
  List<Map<String, dynamic>> _allPenugasanList = [];
  StreamSubscription<QuerySnapshot<Map<String, dynamic>>>?
  _allPenugasanSubscription;
  StreamSubscription<QuerySnapshot<Map<String, dynamic>>>?
  _allTugasSubscription;

  bool _loading = true;
  bool _saving = false;

  final Set<String> _reviewing = {};

  StreamSubscription<QuerySnapshot<Map<String, dynamic>>>?
  _assignmentSubscription;

  bool _sedangMengambilLokasi = false;

  Map<String, dynamic>? _tugasData;

  List<QueryDocumentSnapshot<Map<String, dynamic>>> _penugasan = [];

  @override
  void initState() {
    super.initState();

    _loadPage();
  }

  @override
  void dispose() {
    _assignmentSubscription?.cancel();
    _allPenugasanSubscription?.cancel();
    _allTugasSubscription?.cancel();

    _judulController.dispose();

    _deskripsiController.dispose();

    _tempatController.dispose();

    _staffSearchController.dispose();

    super.dispose();
  }

  Future<void> _loadPage() async {
    try {
      await _loadStaff();
      await _loadWorkloadData();

      _allTugasSubscription = _firestore.collection('tugas').snapshots().listen(
        (snap) {
          if (!mounted) return;
          setState(() {
            _allTugasMap = {for (final d in snap.docs) d.id: d.data()};
          });
        },
      );

      _allPenugasanSubscription = _firestore
          .collection('penugasan')
          .snapshots()
          .listen((snap) {
            if (!mounted) return;
            setState(() {
              _allPenugasanList = snap.docs
                  .map((d) => {'_id': d.id, ...d.data()})
                  .toList();
            });
          });

      if (widget.tugasId != null) {
        await _loadTugas();

        if (!mounted) return;

        _assignmentSubscription = _firestore
            .collection('penugasan')
            .where('tugas_id', isEqualTo: widget.tugasId)
            .snapshots()
            .listen(
              (snapshot) {
                if (!mounted) return;

                setState(() {
                  _penugasan = snapshot.docs;

                  if (widget.modeLihat) {
                    _stafDipilih
                      ..clear()
                      ..addAll(
                        snapshot.docs
                            .map(
                              (doc) =>
                                  (doc.data()['staff_id'] ?? '').toString(),
                            )
                            .where((id) => id.isNotEmpty),
                      );
                  }
                });
              },

              onError: (Object error) =>
                  _message('Gagal memperbarui status: $error', error: true),
            );
      }
    } catch (e) {
      if (mounted) {
        _message('Gagal memuat data: $e', error: true);
      }
    } finally {
      if (mounted) {
        setState(() {
          _loading = false;
        });
      }
    }
  }

  Future<void> _loadWorkloadData() async {
    final snaps = await Future.wait([
      _firestore.collection('tugas').get(),
      _firestore.collection('penugasan').get(),
    ]);
    _allTugasMap = {for (final d in snaps[0].docs) d.id: d.data()};
    _allPenugasanList = snaps[1].docs
        .map((d) => {'_id': d.id, ...d.data()})
        .toList();
  }

  Future<void> _loadStaff() async {
    final snapshot = await _firestore.collection('users').get();

    _namaStaff.clear();

    _daftarStaff = [];

    for (final doc in snapshot.docs) {
      final staff = staffFromDocument(doc.id, doc.data());

      final nama = staffDisplayName(staff);

      _namaStaff[doc.id] = nama;

      _namaStaff[staff['id'].toString()] = nama;

      if (isSelectableStaff(staff)) {
        _daftarStaff.add(staff);
      }
    }

    _daftarStaff.sort(
      (a, b) =>
          (a['nama'] ?? '').toString().compareTo((b['nama'] ?? '').toString()),
    );
  }

  // ─────────────────────── Pengecekan Bentrok Jadwal Staff ───────────────────────

  DateTime? _parseAnyDate(dynamic v) {
    if (v is Timestamp) return v.toDate();
    if (v is DateTime) return v;
    if (v is String && v.trim().isNotEmpty) return DateTime.tryParse(v.trim());
    return null;
  }

  bool _isStatusAktif(dynamic rawStatus) {
    final s = (rawStatus ?? 'pending').toString().toLowerCase().trim();
    return s != 'disetujui' &&
        s != 'selesai' &&
        s != 'dihentikan' &&
        s != 'antrean' &&
        s != 'menunggu giliran';
  }

  String _rentangTanggal(DateTime s, DateTime e) {
    final a = DateTime(s.year, s.month, s.day);
    final b = DateTime(e.year, e.month, e.day);
    if (a == b) return _formatDate(a);
    return '${_formatDate(a)} - ${_formatDate(b)}';
  }

  /// Mencari tugas lain milik staff yang belum selesai dan rentang tanggalnya
  /// beririsan (per hari) dengan rentang [mulai] s/d [selesai].
  /// Aturan: satu staf hanya mengerjakan satu tugas dalam satu hari
  /// (termasuk tugas luar kantor). Tugas yang sedang diedit diabaikan.
  /// Mengembalikan data tugas yang bentrok, atau `null` jika tidak ada.
  Map<String, dynamic>? _cariBentrokStaff(
    String staffId, {
    required DateTime? mulai,
    required DateTime? selesai,
  }) {
    if (mulai == null) return null;
    final newStart = DateTime(mulai.year, mulai.month, mulai.day);
    final endRaw = selesai ?? mulai;
    final newEndCandidate = DateTime(endRaw.year, endRaw.month, endRaw.day);
    final newEnd = newEndCandidate.isBefore(newStart)
        ? newStart
        : newEndCandidate;

    final staffNameLow = (_namaStaff[staffId] ?? '').trim().toLowerCase();

    for (final a in _allPenugasanList) {
      final tugasId = (a['tugas_id'] ?? '').toString().trim();
      // Abaikan tugas yang sedang diedit agar tidak bentrok dengan dirinya.
      if (widget.tugasId != null && tugasId == widget.tugasId) continue;

      final aUid =
          (a['staff_uid'] ??
                  a['staff_id'] ??
                  a['uid_staff'] ??
                  a['user_id'] ??
                  '')
              .toString()
              .trim();
      final aName = (a['staff_nama'] ?? a['nama_staff'] ?? '')
          .toString()
          .trim()
          .toLowerCase();

      final bool matchStaff =
          (aUid.isNotEmpty && aUid == staffId) ||
          (aUid.isEmpty && staffNameLow.isNotEmpty && aName == staffNameLow);
      if (!matchStaff) continue;

      // Hanya tugas yang masih aktif yang memblokir jadwal.
      if (!_isStatusAktif(a['status'])) continue;

      final task = _allTugasMap[tugasId];
      final tenggat = _parseAnyDate(
        task?['tanggal_selesai_tugas'] ?? a['deadline'] ?? a['tenggat'],
      );
      final diberikan =
          _parseAnyDate(
            task?['tanggal_mulai_tugas'] ??
                task?['tanggal_tugas_diberikan'] ??
                a['created_at'] ??
                a['tanggal_diberikan'],
          ) ??
          tenggat;
      if (diberikan == null) continue;

      final s = DateTime(diberikan.year, diberikan.month, diberikan.day);
      final eRaw = tenggat ?? diberikan;
      final eDay = DateTime(eRaw.year, eRaw.month, eRaw.day);
      final lo = s.isBefore(eDay) ? s : eDay;
      final hi = s.isBefore(eDay) ? eDay : s;

      final bool overlap = !newEnd.isBefore(lo) && !newStart.isAfter(hi);
      if (overlap) {
        return {
          'judul':
              (task?['judul'] ??
                      a['judul'] ??
                      a['tugas_judul'] ??
                      'Tugas tanpa judul')
                  .toString(),
          'mulai': lo,
          'selesai': hi,
        };
      }
    }
    return null;
  }

  String _pesanBentrok(String staffId, Map<String, dynamic> bentrok) {
    final nama = _staffName(staffId);
    final judul = bentrok['judul'].toString();
    final rentang = _rentangTanggal(
      bentrok['mulai'] as DateTime,
      bentrok['selesai'] as DateTime,
    );
    return 'Staf $nama sudah memiliki tugas "$judul" pada $rentang. '
        'Satu staf hanya dapat mengerjakan satu tugas dalam satu hari, '
        'termasuk tugas luar kantor.';
  }

  /// Mengembalikan alasan penolakan jika jadwal staff bentrok dengan tugas lain
  /// pada rentang tanggal [mulai] s/d [selesai], atau `null` jika jadwal kosong.
  String? _cekBentrokStaff(
    String staffId, {
    required DateTime? mulai,
    required DateTime? selesai,
  }) {

    final refDate = targetMonth ?? _tanggalMulai ?? DateTime.now();
    final nama = _staffName(staffId);
    final stats = _hitungKuotaStaff(staffId, targetMonth: refDate);

    final int active = stats['active'] ?? 0;

    if (active >= _maxActiveTugas) {
      return 'Staf $nama sedang memiliki $active/$_maxActiveTugas tugas aktif. '
          'Selesaikan tugas aktif terlebih dahulu sebelum memberikan tugas baru.';
    }
    return null;

    final bentrok = _cariBentrokStaff(staffId, mulai: mulai, selesai: selesai);
    return bentrok == null ? null : _pesanBentrok(staffId, bentrok);

  }

  Future<void> _loadTugas() async {
    final doc = await _firestore.collection('tugas').doc(widget.tugasId).get();

    if (!doc.exists) {
      throw Exception('Data tugas tidak ditemukan.');
    }

    final data = doc.data()!;

    _tugasData = data;

    _judulController.text = (data['judul'] ?? '').toString();

    _deskripsiController.text = (data['deskripsi'] ?? '').toString();

    _tempatController.text = (data['tempat_tugas'] ?? '').toString();

    _latitude = (data['latitude'] as num?)?.toDouble();

    _longitude = (data['longitude'] as num?)?.toDouble();

    _prioritas = (data['prioritas'] ?? 'sedang').toString().toLowerCase();

    final start = _asDate(data['tanggal_mulai_tugas']);

    final end = _asDate(data['tanggal_selesai_tugas']);

    _tanggalMulai = start == null
        ? null
        : DateTime(start.year, start.month, start.day);

    _jamMulai = start == null
        ? null
        : TimeOfDay(hour: start.hour, minute: start.minute);

    _tanggalSelesai = end == null
        ? null
        : DateTime(end.year, end.month, end.day);

    _jamSelesai = end == null
        ? null
        : TimeOfDay(hour: end.hour, minute: end.minute);

    final assignmentSnapshot = await _firestore
        .collection('penugasan')
        .where('tugas_id', isEqualTo: widget.tugasId)
        .get();

    _penugasan = assignmentSnapshot.docs;

    _stafDipilih.clear();

    for (final assignment in assignmentSnapshot.docs) {
      final staffId = (assignment.data()['staff_id'] ?? '').toString();

      if (staffId.isNotEmpty) {
        _stafDipilih.add(staffId);

        final savedName = (assignment.data()['staff_nama'] ?? '')
            .toString()
            .trim();

        if (!_namaStaff.containsKey(staffId) && savedName.isNotEmpty) {
          _namaStaff[staffId] = savedName;
        }
      }
    }
  }

  DateTime? _asDate(dynamic value) {
    if (value is Timestamp) {
      return value.toDate();
    }

    return null;
  }

  Future<void> _pilihTanggalMulai() async {
    final result = await showDatePicker(
      context: context,

      initialDate: _tanggalMulai ?? DateTime.now(),

      firstDate: DateTime(1900),

      lastDate: DateTime(2100, 12, 31),
    );

    if (result != null) {
      setState(() {
        _tanggalMulai = result;
      });
    }
  }

  Future<void> _pilihJamMulai() async {
    final result = await showTimePicker(
      context: context,

      initialTime: _jamMulai ?? TimeOfDay.now(),
    );

    if (result != null) {
      setState(() {
        _jamMulai = result;
      });
    }
  }

  Future<void> _pilihTanggalSelesai() async {
    final firstDate = _tanggalMulai ?? DateUtils.dateOnly(DateTime.now());

    final previousDate = _tanggalSelesai ?? firstDate;

    final result = await showDatePicker(
      context: context,

      initialDate: previousDate.isBefore(firstDate) ? firstDate : previousDate,

      firstDate: firstDate,

      lastDate: DateTime(2100, 12, 31),
    );

    if (result != null) {
      setState(() {
        _tanggalSelesai = result;
      });
    }
  }

  Future<void> _pilihJamSelesai() async {
    final result = await showTimePicker(
      context: context,

      initialTime: _jamSelesai ?? TimeOfDay.now(),
    );

    if (result != null) {
      setState(() {
        _jamSelesai = result;
      });
    }
  }

  Future<void> _ambilLokasiSaatIni() async {
    setState(() {
      _sedangMengambilLokasi = true;
    });

    try {
      final serviceEnabled = await Geolocator.isLocationServiceEnabled();

      if (!serviceEnabled) {
        _message('Layanan lokasi (GPS) sedang nonaktif.', error: true);

        return;
      }

      var permission = await Geolocator.checkPermission();

      if (permission == LocationPermission.denied) {
        permission = await Geolocator.requestPermission();
      }

      if (permission == LocationPermission.denied) {
        _message('Izin lokasi ditolak.', error: true);

        return;
      }

      if (permission == LocationPermission.deniedForever) {
        _message('Izin lokasi ditolak permanen.', error: true);

        return;
      }

      final position = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.high,
        ),
      );

      setState(() {
        _latitude = position.latitude;

        _longitude = position.longitude;

        if (_tempatController.text.trim().isEmpty) {
          _tempatController.text =
              'Lat: ${position.latitude.toStringAsFixed(6)}, '
              'Lng: ${position.longitude.toStringAsFixed(6)}';
        }
      });

      _message('Lokasi berhasil diambil');
    } catch (e) {
      _message('Gagal mengambil lokasi.', error: true);
    } finally {
      if (mounted) {
        setState(() {
          _sedangMengambilLokasi = false;
        });
      }
    }
  }

  Future<void> _pilihLokasiDariPeta() async {
    final hasil = await Navigator.push<LocationPickResult>(
      context,

      MaterialPageRoute(
        builder: (_) => LocationPickerPage(
          initialTempat: _tempatController.text.trim(),

          initialLatitude: _latitude,

          initialLongitude: _longitude,
        ),
      ),
    );

    if (hasil == null) {
      return;
    }

    setState(() {
      _tempatController.text = hasil.tempat;

      _latitude = hasil.latitude;

      _longitude = hasil.longitude;
    });
  }

  Future<void> _bukaMaps() async {
    if (_latitude == null || _longitude == null) {
      return;
    }

    final uri = Uri.parse(
      'https://www.google.com/maps/dir/?api=1'
      '&destination=$_latitude,$_longitude'
      '&travelmode=driving',
    );

    await launchUrl(uri, mode: LaunchMode.externalApplication);
  }

  DateTime _gabungkanTanggalDanJam(DateTime tanggal, TimeOfDay jam) {
    return DateTime(
      tanggal.year,

      tanggal.month,

      tanggal.day,

      jam.hour,

      jam.minute,
    );
  }

  Future<void> _simpanTugas() async {
    if (widget.modeLihat) {
      return;
    }

    if (!_formKey.currentState!.validate()) {
      return;
    }

    if (_tanggalMulai == null || _jamMulai == null) {
      _message('Tanggal dan jam mulai wajib dipilih.', error: true);

      return;
    }

    if (_tanggalSelesai == null || _jamSelesai == null) {
      _message('Tanggal dan jam selesai wajib dipilih.', error: true);

      return;
    }

    if (_stafDipilih.isEmpty) {
      _message('Pilih minimal 1 staf.', error: true);

      return;
    }

    final mulai = _gabungkanTanggalDanJam(_tanggalMulai!, _jamMulai!);

    final selesai = _gabungkanTanggalDanJam(_tanggalSelesai!, _jamSelesai!);

    if (!selesai.isAfter(mulai)) {
      _message('Waktu selesai harus setelah waktu mulai.', error: true);

      return;
    }

    // segarkan data penugasan terbaru sebelum validasi akhir
    await _loadWorkloadData();

    // Validasi bentrok jadwal: satu staf hanya satu tugas per hari
    // (termasuk tugas luar kantor).
    for (final staffId in _stafDipilih) {
      final alasan = _cekBentrokStaff(staffId, mulai: mulai, selesai: selesai);
      if (alasan != null) {
        _message(alasan, error: true);
        return;
      }
    }

    final currentUser = _auth.currentUser;

    if (currentUser == null) {
      _message('Sesi admin tidak ditemukan.', error: true);

      return;
    }

    setState(() {
      _saving = true;
    });

    try {
      final tugasRef = widget.tugasId == null
          ? _firestore.collection('tugas').doc()
          : _firestore.collection('tugas').doc(widget.tugasId);

      final data = <String, dynamic>{
        'judul': _judulController.text.trim(),

        'deskripsi': _deskripsiController.text.trim(),

        'dibuat_oleh': widget.tugasId == null
            ? currentUser.uid
            : (_tugasData?['dibuat_oleh'] ?? currentUser.uid),

        'tanggal_mulai_tugas': Timestamp.fromDate(mulai),

        'tanggal_selesai_tugas': Timestamp.fromDate(selesai),

        'tempat_tugas': _tempatController.text.trim(),

        'latitude': _latitude,

        'longitude': _longitude,

        'prioritas': _prioritas.toLowerCase(),
        'staff_ids': _stafDipilih.toList()..sort(),

        'updated_at': FieldValue.serverTimestamp(),
      };

      if (widget.tugasId == null) {
        data['tanggal_tugas_diberikan'] = FieldValue.serverTimestamp();

        data['created_at'] = FieldValue.serverTimestamp();
      }

      final oldAssignments = await _firestore
          .collection('penugasan')
          .where('tugas_id', isEqualTo: tugasRef.id)
          .get();

      final oldByStaff =
          <String, QueryDocumentSnapshot<Map<String, dynamic>>>{};

      for (final doc in oldAssignments.docs) {
        final staffId = (doc.data()['staff_id'] ?? '').toString();

        if (staffId.isNotEmpty) {
          oldByStaff[staffId] = doc;
        }
      }

      final batch = _firestore.batch();

      batch.set(tugasRef, data, SetOptions(merge: true));

      for (final staffId in _stafDipilih) {
        final existing = oldByStaff[staffId];

        final ref =
            existing?.reference ?? _firestore.collection('penugasan').doc();

        if (existing == null) {
          batch.set(ref, {
            'tugas_id': tugasRef.id,

            'staff_id': staffId,

            'staff_nama': _staffName(staffId),

            'status': 'pending',

            'file_hasil_url': '',

            'file_hasil_nama': '',

            'catatan_staff': '',

            'catatan_revisi': '',

            'created_at': FieldValue.serverTimestamp(),

            'updated_at': FieldValue.serverTimestamp(),
          });
        } else {
          batch.update(ref, {
            'staff_nama': _staffName(staffId),

            'updated_at': FieldValue.serverTimestamp(),
          });
        }
      }

      for (final old in oldAssignments.docs) {
        final oldData = old.data();
        final staffId = (oldData['staff_id'] ?? '').toString();
        final oldStatus = (oldData['status'] ?? 'pending')
            .toString()
            .toLowerCase()
            .trim();

        if (!_stafDipilih.contains(staffId)) {
          if (oldStatus != 'pending' && oldStatus != 'dihentikan') {
            throw StateError(
              'Staf ${_staffName(staffId)} sudah memulai tugas ($oldStatus) dan tidak dapat dihapus dari penugasan.',
            );
          }
          batch.delete(old.reference);
        }
      }

      await batch.commit();

      if (!mounted) return;

      _message(
        widget.tugasId == null
            ? 'Tugas berhasil ditambahkan.'
            : 'Tugas berhasil diperbarui.',
      );

      Navigator.pop(context, true);
    } catch (e) {
      if (mounted) {
        _message('Gagal menyimpan tugas: $e', error: true);
      }
    } finally {
      if (mounted) {
        setState(() {
          _saving = false;
        });
      }
    }
  }

  Future<void> _bukaFile(String url) async {
    try {
      if (!await launchUrl(
        Uri.parse(url),

        mode: LaunchMode.externalApplication,
      )) {
        throw StateError('File tidak dapat dibuka.');
      }
    } catch (e) {
      _message('Gagal membuka file: $e', error: true);
    }
  }

  /// Meminta signed URL dari backend gratis Supabase Edge Functions.
  /// Backend memverifikasi Firebase ID token dan hak akses penugasan.
  Future<String> _ambilUrlFileDariEdgeFunction(
    String assignmentId, {
    required String kind,
  }) async {
    final user = _auth.currentUser;
    if (user == null) {
      throw StateError('Silakan login kembali.');
    }

    final token = await user.getIdToken();
    if (token == null || token.isEmpty) {
      throw StateError('Token Firebase tidak tersedia.');
    }

    final response = await http.post(
      Uri.parse(
        'https://uxdloenucntsmcviskfo.supabase.co/functions/v1/get-assignment-file-url',
      ),
      headers: {
        'Authorization': 'Bearer $token',
        'Content-Type': 'application/json',
      },
      body: jsonEncode({'assignmentId': assignmentId, 'kind': kind}),
    );

    final decoded = jsonDecode(response.body);
    if (decoded is! Map) {
      throw StateError('Respons backend tidak valid.');
    }
    final result = Map<String, dynamic>.from(decoded);
    if (response.statusCode != 200) {
      throw StateError(
        (result['error'] ?? result['message'] ?? 'HTTP ${response.statusCode}')
            .toString(),
      );
    }
    final url = (result['url'] ?? '').toString();
    if (url.isEmpty) {
      throw StateError('Backend tidak mengirim URL file.');
    }
    return url;
  }

  Future<void> _previewHasilStaff(String id, Map<String, dynamic> data) async {
    if (_reviewing.contains(id)) return;
    setState(() => _reviewing.add(id));
    try {
      final path = (data['file_hasil_path'] ?? '').toString().trim();
      final oldUrl = (data['file_hasil_url'] ?? '').toString().trim();
      final name = (data['file_hasil_nama'] ?? 'Dokumen').toString();
      await StaffAdminApi.openInAppFilePreview(
        context,
        namaFile: name,
        path: path,
        fallbackUrl: oldUrl,
        assignmentId: id,
        tugasId: widget.tugasId,
        kind: 'hasil',
      );
    } catch (e) {
      _message('Gagal membuka hasil pekerjaan: $e', error: true);
    } finally {
      if (mounted) setState(() => _reviewing.remove(id));
    }
  }

  String _contentType(String? extension) {
    switch (extension?.toLowerCase()) {
      case 'pdf':
        return 'application/pdf';
      case 'jpg':
      case 'jpeg':
        return 'image/jpeg';
      case 'png':
        return 'image/png';
      case 'docx':
        return 'application/vnd.openxmlformats-officedocument.wordprocessingml.document';
      default:
        return 'application/octet-stream';
    }
  }

  Future<void> _editCatatanRevisi(String id, String awal) async {
    final result = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (_) => _RevisionDialog(catatanAwal: awal, isEdit: true),
    );
    if (result == null || !mounted) return;
    final catatan = (result['catatan'] ?? '').toString().trim();
    if (catatan.isEmpty) return;
    final selected = result['file'] as PlatformFile?;
    final preBytes = result['bytes'] as Uint8List?;
    final preName = (result['fileName'] ?? selected?.name ?? '').toString();
    final preExt = (result['extension'] ?? selected?.extension ?? '')
        .toString();
    try {
      String? newPath;
      String? newName;
      if (selected != null || (preBytes != null && preBytes.isNotEmpty)) {
        final bytes = (preBytes != null && preBytes.isNotEmpty)
            ? preBytes
            : await selected!.readAsBytes();
        final uploaded = await _storage.uploadHasilTugas(
          tugasId: 'revisi_$id',
          namaFile: preName.isNotEmpty ? preName : 'Lampiran_Revisi.pdf',
          bytes: bytes,
          contentType: _contentType(preExt),
        );
        newPath = uploaded.path;
        newName = uploaded.namaFile;
      }
      await _firestore.runTransaction((tx) async {
        final ref = _firestore.collection('penugasan').doc(id);
        final snap = await tx.get(ref);
        if (snap.data()?['status'] != 'revisi') {
          throw StateError('Revisi sudah ditanggapi Staff atau tidak aktif.');
        }
        final data = snap.data()!;
        final revisiId = (data['revisi_aktif_id'] ?? '').toString();
        final updates = <String, dynamic>{
          'catatan_revisi': catatan,
          'updated_at': FieldValue.serverTimestamp(),
          if (newPath != null) 'file_revisi_path': newPath,
          if (newPath != null) 'file_revisi_url': '',
          if (newPath != null) 'file_revisi_provider': 'supabase',
          if (newName != null) 'file_revisi_nama': newName,
          if (newPath != null)
            'file_revisi_uploaded_by': FirebaseAuth.instance.currentUser!.uid,
        };
        tx.update(ref, updates);
        if (revisiId.isNotEmpty) {
          tx.update(ref.collection('riwayat_revisi').doc(revisiId), {
            'catatan_atasan': catatan,
            if (newPath != null) 'file_revisi_path': newPath,
            if (newName != null) 'file_revisi_nama': newName,
            'updated_at': FieldValue.serverTimestamp(),
          });
        }
      });
      _message('Revisi aktif berhasil diperbarui.');
    } catch (e) {
      _message('Gagal mengedit revisi: $e', error: true);
    }
  }

  Future<void> _hentikanPenugasan(String id) async {
    final controller = TextEditingController();
    PlatformFile? file;
    Uint8List? fileBytes;
    String? fileError;

    final result = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, update) => AlertDialog(
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(18),
          ),
          title: const Text(
            'Hentikan Penugasan',
            style: TextStyle(color: biruTua, fontWeight: FontWeight.bold),
          ),
          content: SizedBox(
            width: 420,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextField(
                  controller: controller,
                  maxLines: 3,
                  decoration: InputDecoration(
                    labelText: 'Alasan penghentian (wajib)',
                    hintText: 'Tuliskan alasan tugas dihentikan...',
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                InkWell(
                  onTap: () async {
                    try {
                      final picked = await FilePicker.pickFile(
                        type: FileType.custom,
                        allowedExtensions: const [
                          'pdf',
                          'png',
                          'jpg',
                          'jpeg',
                          'docx',
                        ],
                      );
                      if (picked != null) {
                        final b = await picked.readAsBytes();
                        update(() {
                          file = picked;
                          fileBytes = b;
                          fileError = null;
                        });
                      }
                    } catch (e) {
                      update(() => fileError = 'Gagal membaca file: $e');
                    }
                  },
                  borderRadius: BorderRadius.circular(12),
                  child: Container(
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 12,
                    ),
                    decoration: BoxDecoration(
                      color: const Color(0xFFF0F6FF),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: biruSedang.withOpacity(0.35)),
                    ),
                    child: Row(
                      children: [
                        const Icon(
                          Icons.upload_file_rounded,
                          color: biruSedang,
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            file != null
                                ? file!.name
                                : 'Lampirkan dokumen / bukti penghentian (opsional)',
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: file != null
                                  ? FontWeight.w600
                                  : FontWeight.normal,
                              color: biruTua,
                            ),
                          ),
                        ),
                        if (file != null)
                          IconButton(
                            icon: const Icon(Icons.close, size: 18),
                            padding: EdgeInsets.zero,
                            constraints: const BoxConstraints(),
                            onPressed: () => update(() {
                              file = null;
                              fileBytes = null;
                            }),
                          ),
                      ],
                    ),
                  ),
                ),
                if (fileError != null) ...[
                  const SizedBox(height: 6),
                  Text(
                    fileError!,
                    style: TextStyle(color: Colors.red.shade700, fontSize: 12),
                  ),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Batal'),
            ),
            FilledButton(
              style: FilledButton.styleFrom(
                backgroundColor: const Color(0xFFB42318),
              ),
              onPressed: () {
                if (controller.text.trim().isNotEmpty) {
                  Navigator.pop(ctx, {
                    'alasan': controller.text.trim(),
                    'file': file,
                    'bytes': fileBytes,
                  });
                }
              },
              child: const Text('Hentikan Tugas'),
            ),
          ],
        ),
      ),
    );
    Future<void>.delayed(const Duration(milliseconds: 300), controller.dispose);
    if (result == null) return;
    try {
      String path = '';
      final picked = result['file'] as PlatformFile?;
      final preBytes = result['bytes'] as Uint8List?;
      if (picked != null) {
        final bytes = (preBytes != null && preBytes.isNotEmpty)
            ? preBytes
            : await picked.readAsBytes();
        final uploaded = await _storage.uploadHasilTugas(
          tugasId: 'penghentian_$id',
          namaFile: picked.name,
          bytes: bytes,
          contentType: _contentType(picked.extension),
        );
        path = uploaded.path;
      }
      await _firestore.runTransaction((tx) async {
        final ref = _firestore.collection('penugasan').doc(id);
        final snap = await tx.get(ref);
        final status = (snap.data()?['status'] ?? '').toString();
        if (status == 'dihentikan' || status == 'disetujui') {
          throw StateError('Penugasan tidak dapat dihentikan.');
        }
        tx.update(ref, {
          'status': 'dihentikan',
          'status_sebelum_dihentikan': status,
          'alasan_penghentian': result['alasan'],
          'bukti_penghentian_path': path,
          'tanggal_dihentikan': FieldValue.serverTimestamp(),
          'updated_at': FieldValue.serverTimestamp(),
        });
      });
      _message('Penugasan telah dihentikan.');
      await _loadPage();
    } catch (e) {
      _message('Gagal menghentikan tugas: $e', error: true);
    }
  }

  Future<void> _mulaiUlangPenugasan(String id) async {
    if (widget.tugasId == null) return;
    final disimpan = await Navigator.push<bool>(
      context,
      MaterialPageRoute(
        builder: (_) =>
            DetailTugasAdminPage(tugasId: widget.tugasId, modeLihat: false),
      ),
    );
    if (disimpan != true || !mounted) return;
    final lanjut = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Mulai Ulang Penugasan'),
        content: const Text(
          'Pastikan data tugas, jadwal, lokasi dan Staff sudah diperbarui pada form edit tugas. Aktifkan kembali dengan status Pending?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Batal'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Aktifkan'),
          ),
        ],
      ),
    );
    if (lanjut != true) return;
    try {
      await _firestore.runTransaction((tx) async {
        final ref = _firestore.collection('penugasan').doc(id);
        final snap = await tx.get(ref);
        if (snap.data()?['status'] != 'dihentikan') {
          throw StateError('Penugasan tidak dihentikan.');
        }
        final hasKendala = (snap.data()?['kendala_aktif_id'] ?? '')
            .toString()
            .isNotEmpty;
        tx.update(ref, {
          'status': hasKendala ? 'terkendala' : 'pending',
          'tanggal_diaktifkan_ulang': FieldValue.serverTimestamp(),
          'updated_at': FieldValue.serverTimestamp(),
        });
      });
      _message('Penugasan kembali Pending.');
      await _loadPage();
    } catch (e) {
      _message('Gagal memulai ulang: $e', error: true);
    }
  }

  Future<void> _pulihkanRevisiLama(String id) async {
    if (_reviewing.contains(id)) return;
    final lanjut = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Hubungkan Revisi Lama'),
        content: const Text(
          'Sistem akan menghubungkan instruksi revisi yang sudah ada dengan '
          'riwayat revisi, tanpa mengubah catatan atau lampiran. Lanjutkan?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Batal'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Hubungkan'),
          ),
        ],
      ),
    );
    if (lanjut != true || !mounted) return;
    setState(() => _reviewing.add(id));
    try {
      final adminUid = _auth.currentUser?.uid;
      if (adminUid == null) {
        throw StateError('Silakan login ulang sebagai Atasan.');
      }
      final assignmentRef = _firestore.collection('penugasan').doc(id);
      final history = await assignmentRef.collection('riwayat_revisi').get();
      final pending = history.docs
          .where(
            (d) =>
                (d.data()['status'] ?? '').toString() == 'menunggu_perbaikan' &&
                (d.data()['hasil_pengumpulan_id'] ?? '').toString().isEmpty,
          )
          .toList();
      if (pending.length > 1) {
        throw StateError(
          'Ada lebih dari satu instruksi revisi yang belum '
          'ditanggapi. Periksa riwayat terlebih dahulu agar tidak salah pasangan.',
        );
      }
      final revisionRef = pending.isEmpty
          ? assignmentRef.collection('riwayat_revisi').doc()
          : pending.single.reference;
      await _firestore.runTransaction((tx) async {
        final assignment = await tx.get(assignmentRef);
        if (!assignment.exists) throw StateError('Penugasan tidak ditemukan.');
        final data = assignment.data()!;
        if (data['status'] != 'revisi') {
          throw StateError('Status tugas bukan revisi. Muat ulang halaman.');
        }
        if ((data['revisi_aktif_id'] ?? '').toString().isNotEmpty) {
          throw StateError('Revisi sudah terhubung. Muat ulang halaman.');
        }
        if ((data['kendala_aktif_id'] ?? '').toString().isNotEmpty) {
          throw StateError('Selesaikan kendala aktif terlebih dahulu.');
        }
        final catatan = (data['catatan_revisi'] ?? '').toString().trim();
        if (catatan.isEmpty) {
          throw StateError('Catatan revisi lama kosong. Periksa data tugas.');
        }
        if (pending.isNotEmpty) {
          final existing = await tx.get(revisionRef);
          if (!existing.exists ||
              existing.data()?['status'] != 'menunggu_perbaikan' ||
              (existing.data()?['hasil_pengumpulan_id'] ?? '')
                  .toString()
                  .isNotEmpty) {
            throw StateError('Riwayat revisi berubah. Muat ulang halaman.');
          }
        }
        if (pending.isEmpty) {
          tx.set(revisionRef, {
            'penugasan_id': id,
            'atasan_id': adminUid,
            'catatan_atasan': catatan,
            'file_revisi_path': (data['file_revisi_path'] ?? '').toString(),
            'file_revisi_nama': (data['file_revisi_nama'] ?? '').toString(),
            'status': 'menunggu_perbaikan',
            'created_at': FieldValue.serverTimestamp(),
          });
        }
        tx.update(assignmentRef, {
          'revisi_aktif_id': revisionRef.id,
          'updated_at': FieldValue.serverTimestamp(),
        });
      });
      _message(
        'Revisi lama berhasil dihubungkan. Staff dapat mengirim perbaikan.',
      );
    } catch (e) {
      _message('Gagal menghubungkan revisi lama: $e', error: true);
    } finally {
      if (mounted) setState(() => _reviewing.remove(id));
    }
  }

  Future<void> _mintaRevisi(String id) async {
    if (_reviewing.contains(id)) return;

    final result = await showDialog<Map<String, dynamic>>(
      context: context,

      builder: (_) => const _RevisionDialog(),
    );

    if (!mounted || result == null) return;

    setState(() => _reviewing.add(id));

    try {
      final selected = result['file'] as PlatformFile?;
      final preBytes = result['bytes'] as Uint8List?;
      final preName = (result['fileName'] ?? selected?.name ?? '').toString();
      final preExt = (result['extension'] ?? selected?.extension ?? '')
          .toString();

      String path = '';
      String name = '';

      if (selected != null || (preBytes != null && preBytes.isNotEmpty)) {
        final bytes = (preBytes != null && preBytes.isNotEmpty)
            ? preBytes
            : await selected!.readAsBytes();

        final uploaded = await _storage.uploadHasilTugas(
          tugasId: 'revisi_$id',
          namaFile: preName.isNotEmpty ? preName : 'Lampiran_Revisi.pdf',
          bytes: bytes,
          contentType: _contentType(preExt),
        );

        path = uploaded.path;
        name = uploaded.namaFile;
      }

      final assignmentRef = _firestore.collection('penugasan').doc(id);
      final revisionRef = assignmentRef.collection('riwayat_revisi').doc();
      final adminUid = _auth.currentUser?.uid;
      if (adminUid == null) {
        throw StateError('Sesi Atasan berakhir. Silakan login kembali.');
      }
      await _firestore.runTransaction((tx) async {
        final current = await tx.get(assignmentRef);
        if (!current.exists) throw StateError('Penugasan tidak ditemukan.');
        final data = current.data()!;
        final status = (data['status'] ?? '').toString();
        final existingId = (data['revisi_aktif_id'] ?? '').toString();
        if (existingId.isNotEmpty) {
          throw StateError(
            'Masih ada revisi aktif. Selesaikan revisi sebelumnya.',
          );
        }
        if (status != 'dikumpulkan' && status != 'revisi') {
          throw StateError(
            'Revisi hanya dapat diminta setelah hasil dikumpulkan.',
          );
        }
        if ((data['kendala_aktif_id'] ?? '').toString().isNotEmpty) {
          throw StateError('Selesaikan kendala aktif terlebih dahulu.');
        }
        tx.set(revisionRef, {
          'penugasan_id': id,
          'catatan_atasan': result['catatan'],
          'file_revisi_path': path,
          'file_revisi_nama': name,
          'atasan_id': adminUid,
          'status': 'menunggu_perbaikan',
          'created_at': FieldValue.serverTimestamp(),
        });
        tx.update(assignmentRef, {
          'status': 'revisi',
          'revisi_aktif_id': revisionRef.id,
          'catatan_revisi': result['catatan'],
          'file_revisi_url': '',
          'file_revisi_path': path,
          'file_revisi_provider': path.isEmpty ? '' : 'supabase',
          'file_revisi_nama': name,
          'file_revisi_uploaded_by': path.isEmpty ? '' : adminUid,
          'tanggal_revisi': FieldValue.serverTimestamp(),
          'updated_at': FieldValue.serverTimestamp(),
        });
      });
      _message('Permintaan revisi berhasil dikirim.');
    } catch (e) {
      _message('Gagal mengirim revisi: $e', error: true);
    } finally {
      if (mounted) setState(() => _reviewing.remove(id));
    }
  }

  Future<void> _setujui(String id) async {
    if (_reviewing.contains(id)) return;

    setState(() => _reviewing.add(id));

    try {
      await transitionAssignment(_firestore, id, 'disetujui');

      if (!mounted) return;

      Navigator.pushReplacement(
        context,

        MaterialPageRoute(builder: (_) => const RiwayatTugasStaffPage()),
      );
    } catch (e) {
      _message('Gagal menyetujui tugas: $e', error: true);
    } finally {
      if (mounted) setState(() => _reviewing.remove(id));
    }
  }

  List<Widget> _hasilPenugasan(String id, Map<String, dynamic> data) {
    final status = (data['status'] ?? 'pending').toString();

    final url = (data['file_hasil_url'] ?? '').toString();

    final path = (data['file_hasil_path'] ?? '').toString();

    final revisionUrl = (data['file_revisi_url'] ?? '').toString();

    final revisionPath = (data['file_revisi_path'] ?? '').toString();

    return [
      if (['dikumpulkan', 'revisi', 'disetujui'].contains(status)) ...[
        const SizedBox(height: 10),

        const _LabelForm(label: 'Keterangan Hasil Pekerjaan'),

        Text(
          (data['catatan_staff'] ?? '').toString().isEmpty
              ? '-'
              : data['catatan_staff'].toString(),
        ),

        const SizedBox(height: 10),

        const _LabelForm(label: 'File Hasil Pekerjaan'),

        if (url.isEmpty && path.isEmpty)
          const Text('-')
        else
          TextButton.icon(
            onPressed: () => _previewHasilStaff(id, data),

            icon: const Icon(Icons.attach_file),

            label: Text(
              (data['file_hasil_nama'] ?? 'Buka file hasil').toString(),
            ),
          ),
      ],

      if ((data['catatan_revisi'] ?? '').toString().isNotEmpty) ...[
        const SizedBox(height: 10),

        const _LabelForm(label: 'Catatan Revisi'),

        Text(data['catatan_revisi'].toString()),
        if (status == 'revisi') ...[
          const SizedBox(height: 10),
          OutlinedButton.icon(
            style: OutlinedButton.styleFrom(
              minimumSize: const Size(0, 44),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(10),
              ),
            ),
            onPressed: () =>
                _editCatatanRevisi(id, data['catatan_revisi'].toString()),
            icon: const Icon(Icons.edit, size: 18),
            label: const Text('Edit Keterangan Revisi'),
          ),
        ],
        if (status == 'revisi' &&
            (data['revisi_aktif_id'] ?? '').toString().isEmpty) ...[
          const SizedBox(height: 10),
          OutlinedButton.icon(
            style: OutlinedButton.styleFrom(
              minimumSize: const Size(0, 44),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(10),
              ),
            ),
            onPressed: _reviewing.contains(id)
                ? null
                : () => _pulihkanRevisiLama(id),
            icon: const Icon(Icons.link, size: 18),
            label: const Text('Hubungkan Revisi Lama'),
          ),
        ],

        if (revisionUrl.isNotEmpty || revisionPath.isNotEmpty) ...[
          const SizedBox(height: 10),
          TextButton.icon(
            onPressed: () async {
              final name = (data['file_revisi_nama'] ?? 'Lampiran revisi')
                  .toString();
              await StaffAdminApi.openInAppFilePreview(
                context,
                namaFile: name,
                path: revisionPath,
                fallbackUrl: revisionUrl,
                assignmentId: id,
                tugasId: widget.tugasId,
                kind: 'revisi',
              );
            },
            icon: const Icon(Icons.attach_file),
            label: Text(
              (data['file_revisi_nama'] ?? 'File pendukung revisi').toString(),
            ),
          ),
        ],
      ],

      StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
        stream: _firestore
            .collection('penugasan')
            .doc(id)
            .collection('riwayat_pengumpulan')
            .orderBy('created_at', descending: true)
            .snapshots(),
        builder: (context, snapshot) {
          if (!snapshot.hasData || snapshot.data!.docs.isEmpty) {
            return const SizedBox.shrink();
          }
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const SizedBox(height: 12),
              const Text(
                'Riwayat Pengumpulan Staff',
                style: TextStyle(fontWeight: FontWeight.bold),
              ),
              ...snapshot.data!.docs.map((doc) {
                final d = doc.data();
                return ListTile(
                  dense: true,
                  title: Text(
                    '${d['jenis'] ?? 'Pengumpulan'}: ${d['keterangan'] ?? ''}',
                  ),
                  subtitle: Text((d['file_nama'] ?? 'Lampiran').toString()),
                  trailing: const Icon(Icons.open_in_new),
                  onTap: () async {
                    try {
                      final url = await _storage.ambilLinkRiwayat(id, doc.id);
                      if (!mounted) return;
                      await Navigator.push(
                        context,
                        MaterialPageRoute<void>(
                          builder: (_) => SimtasFilePreviewPage(
                            namaFile: (d['file_nama'] ?? 'Lampiran').toString(),
                            bytes: Uint8List(0),
                            externalUrl: url,
                          ),
                        ),
                      );
                    } catch (e) {
                      _message('Gagal membuka riwayat: $e', error: true);
                    }
                  },
                );
              }),
            ],
          );
        },
      ),

      if (status == 'dikumpulkan') ...[
        const SizedBox(height: 16),

        Row(
          children: [
            Expanded(
              child: SizedBox(
                height: 48,
                child: OutlinedButton(
                  onPressed: _reviewing.contains(id)
                      ? null
                      : () => _mintaRevisi(id),
                  style: OutlinedButton.styleFrom(
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                  child: const Text(
                    'Minta Revisi',
                    style: TextStyle(fontWeight: FontWeight.bold),
                  ),
                ),
              ),
            ),

            const SizedBox(width: 14),

            Expanded(
              child: SizedBox(
                height: 48,
                child: ElevatedButton(
                  onPressed: _reviewing.contains(id)
                      ? null
                      : () => _setujui(id),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Colors.green.shade700,
                    foregroundColor: Colors.white,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                  child: const Text(
                    'Disetujui',
                    style: TextStyle(fontWeight: FontWeight.bold),
                  ),
                ),
              ),
            ),
          ],
        ),
      ],
    ];
  }

  void _message(String text, {bool error = false}) {
    if (!mounted) return;

    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(text),
          backgroundColor: error ? Colors.red.shade700 : biruTua,
          behavior: SnackBarBehavior.floating,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(10),
          ),
        ),
      );
  }

  String _formatDate(DateTime? date) {
    if (date == null) return '-';

    return '${date.day.toString().padLeft(2, '0')}/'
        '${date.month.toString().padLeft(2, '0')}/'
        '${date.year}';
  }

  String _formatTime(TimeOfDay? time) {
    if (time == null) return '-';

    return '${time.hour.toString().padLeft(2, '0')}:'
        '${time.minute.toString().padLeft(2, '0')}';
  }

  String _staffName(String uid) {
    return _namaStaff[uid] ?? 'Staf tidak ditemukan';
  }

  String? _statusPenugasanStaff(String staffId) {
    for (final doc in _penugasan) {
      final data = doc.data();
      if ((data['staff_id'] ?? '').toString() == staffId) {
        return (data['status'] ?? 'pending').toString().toLowerCase().trim();
      }
    }
    return null;
  }

  bool _stafTerkunci(String staffId) {
    final st = _statusPenugasanStaff(staffId);
    if (st == null || st.isEmpty) return false;
    return st != 'pending' && st != 'dihentikan';
  }

  Color _statusColor(String status) {
    switch (status.toLowerCase().trim()) {
      case 'disetujui':
        return AppTaskStatus.color('disetujui');

      case 'dikumpulkan':
        return AppTaskStatus.color('dikumpulkan');

      case 'berlangsung':
        return biruSedang;

      case 'revisi':
        return AppTaskStatus.color('berlangsung');

      case 'terkendala':
        return AppTaskStatus.color('terkendala');

      default:
        return Colors.grey;
    }
  }

  // ───────────────────────────── Tampilan ─────────────────────────────

  @override
  Widget build(BuildContext context) {
    final bool wide = MediaQuery.of(context).size.width >= 900;
    final String title = widget.modeLihat
        ? 'Detail Tugas'
        : widget.tugasId == null
        ? 'Tambah Tugas'
        : 'Edit Tugas';

    return Scaffold(
      backgroundColor: latarAbu,
      drawer: wide
          ? null
          : const AdminSidebar(currentIndex: _sidebarIndex, isDrawer: true),
      body: Row(
        children: [
          if (wide) const AdminSidebar(currentIndex: _sidebarIndex),
          Expanded(
            child: Column(
              children: [
                AdminHeader(title: title, showSidebar: wide),
                Expanded(
                  child: _loading
                      ? const Center(child: CircularProgressIndicator())
                      : Form(key: _formKey, child: _formBody(wide)),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _formBody(bool wide) {
    return LayoutBuilder(
      builder: (context, c) {
        final bool twoCol = c.maxWidth >= 900;

        return SingleChildScrollView(
          physics: const BouncingScrollPhysics(),
          padding: EdgeInsets.all(wide ? 24 : 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              TextButton.icon(
                onPressed: () => Navigator.maybePop(context),
                icon: const Icon(Icons.arrow_back_rounded, size: 18),
                label: const Text(
                  'Kembali ke Kelola Tugas',
                  style: TextStyle(fontWeight: FontWeight.w700),
                ),
                style: TextButton.styleFrom(foregroundColor: biruSedang),
              ),
              const SizedBox(height: 8),
              if (twoCol)
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(flex: 3, child: _kartuInfo()),
                    const SizedBox(width: 20),
                    Expanded(
                      flex: 2,
                      child: Column(
                        children: [
                          _kartuJadwal(),
                          const SizedBox(height: 16),
                          _kartuStaf(),
                        ],
                      ),
                    ),
                  ],
                )
              else
                Column(
                  children: [
                    _kartuInfo(),
                    const SizedBox(height: 16),
                    _kartuJadwal(),
                    const SizedBox(height: 16),
                    _kartuStaf(),
                  ],
                ),
              if (widget.modeLihat) ...[
                const SizedBox(height: 16),
                _kartuStatusPenugasan(),
              ],
              if (!widget.modeLihat) ...[
                const SizedBox(height: 20),
                Align(
                  alignment: wide ? Alignment.centerRight : Alignment.center,
                  child: SizedBox(
                    width: wide ? 280 : double.infinity,
                    height: 50,
                    child: ElevatedButton(
                      onPressed: _saving ? null : _simpanTugas,
                      style: ElevatedButton.styleFrom(
                        backgroundColor: AppPalette.blue,
                        foregroundColor: Colors.white,
                        elevation: 0,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14),
                        ),
                      ),
                      child: _saving
                          ? const SizedBox(
                              width: 20,
                              height: 20,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: Colors.white,
                              ),
                            )
                          : Text(
                              widget.tugasId == null
                                  ? 'SIMPAN TUGAS'
                                  : 'SIMPAN PERUBAHAN',
                              style: const TextStyle(
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                    ),
                  ),
                ),
              ],
              const SizedBox(height: 24),
            ],
          ),
        );
      },
    );
  }

  /// Kartu putih berjudul, dipakai untuk mengelompokkan isian.
  Widget _kartu({
    required String judul,
    required IconData icon,
    required List<Widget> children,
  }) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        boxShadow: [
          BoxShadow(
            color: biruTua.withOpacity(.05),
            blurRadius: 14,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, color: biruSedang, size: 20),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  judul,
                  style: const TextStyle(
                    fontWeight: FontWeight.bold,
                    color: biruTua,
                    fontSize: AppTypography.body,
                  ),
                ),
              ),
            ],
          ),
          const Divider(height: 24),
          ...children,
        ],
      ),
    );
  }

  Widget _kartuInfo() {
    return _kartu(
      judul: 'Informasi Tugas',
      icon: Icons.assignment_rounded,
      children: [
        const _LabelForm(label: 'Judul Tugas'),
        TextFormField(
          controller: _judulController,
          enabled: !widget.modeLihat,
          decoration: _dekorasi(
            hint: 'Contoh: Pemeliharaan Server Data Center',
          ),
          validator: (value) {
            if (value == null || value.trim().isEmpty) {
              return 'Judul tugas wajib diisi';
            }
            return null;
          },
        ),
        const SizedBox(height: 18),

        const _LabelForm(label: 'Deskripsi Tugas'),
        TextFormField(
          controller: _deskripsiController,
          enabled: !widget.modeLihat,
          maxLines: 5,
          decoration: _dekorasi(
            hint: 'Jelaskan rincian pekerjaan yang perlu dilakukan...',
          ),
          validator: (value) {
            if (value == null || value.trim().isEmpty) {
              return 'Deskripsi tugas wajib diisi';
            }
            return null;
          },
        ),
        const SizedBox(height: 18),

        const _LabelForm(label: 'Tempat Tugas'),
        TextFormField(
          controller: _tempatController,
          enabled: !widget.modeLihat,
          decoration: _dekorasi(hint: 'Contoh: Kantor Dinas Kominfo Lt. 2')
              .copyWith(
                suffixIcon: _sedangMengambilLokasi
                    ? const Padding(
                        padding: EdgeInsets.all(12),
                        child: SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        ),
                      )
                    : widget.modeLihat
                    ? null
                    : IconButton(
                        tooltip: 'Gunakan lokasi saat ini',
                        onPressed: _ambilLokasiSaatIni,
                        icon: const Icon(Icons.my_location),
                      ),
              ),
        ),
        if (!widget.modeLihat) ...[
          const SizedBox(height: 10),
          Align(
            alignment: Alignment.centerLeft,
            child: OutlinedButton.icon(
              onPressed: _pilihLokasiDariPeta,
              icon: const Icon(Icons.map_outlined),
              label: const Text('Pilih dari Peta'),
              style: OutlinedButton.styleFrom(
                foregroundColor: biruSedang,
                side: const BorderSide(color: biruSedang),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
            ),
          ),
        ],
        if (_latitude != null && _longitude != null) ...[
          const SizedBox(height: 10),
          InkWell(
            onTap: _bukaMaps,
            child: Row(
              children: [
                const Icon(Icons.location_on, size: 16, color: biruSedang),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    '${_latitude!.toStringAsFixed(6)}, '
                    '${_longitude!.toStringAsFixed(6)} (Buka Maps)',
                    style: const TextStyle(
                      color: biruSedang,
                      fontSize: AppTypography.small,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }

  Widget _kartuJadwal() {
    return _kartu(
      judul: 'Jadwal & Prioritas',
      icon: Icons.calendar_month_rounded,
      children: [
        const _LabelForm(label: 'Jadwal Mulai Tugas'),
        Row(
          children: [
            Expanded(
              child: _TimeBox(
                label: _formatDate(_tanggalMulai),
                icon: Icons.calendar_today,
                onTap: widget.modeLihat ? null : _pilihTanggalMulai,
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: _TimeBox(
                label: _formatTime(_jamMulai),
                icon: Icons.access_time,
                onTap: widget.modeLihat ? null : _pilihJamMulai,
              ),
            ),
          ],
        ),
        const SizedBox(height: 18),

        const _LabelForm(label: 'Jadwal Selesai Tugas'),
        Row(
          children: [
            Expanded(
              child: _TimeBox(
                label: _formatDate(_tanggalSelesai),
                icon: Icons.calendar_today,
                onTap: widget.modeLihat ? null : _pilihTanggalSelesai,
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: _TimeBox(
                label: _formatTime(_jamSelesai),
                icon: Icons.access_time,
                onTap: widget.modeLihat ? null : _pilihJamSelesai,
              ),
            ),
          ],
        ),
        const SizedBox(height: 18),

        const _LabelForm(label: 'Prioritas Tugas'),
        DropdownButtonFormField<String>(
          value: _prioritas,
          decoration: _dekorasi(hint: 'Pilih prioritas'),
          items: const [
            DropdownMenuItem(value: 'rendah', child: Text('Rendah')),
            DropdownMenuItem(value: 'sedang', child: Text('Sedang')),
            DropdownMenuItem(value: 'tinggi', child: Text('Tinggi')),
          ],
          onChanged: widget.modeLihat
              ? null
              : (value) {
                  if (value != null) {
                    setState(() {
                      _prioritas = value;
                    });
                  }
                },
        ),
        if (!widget.modeLihat) ...[
          const SizedBox(height: 10),
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: const Color(0xFFEAF3FC),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Icon(Icons.info_outline, size: 16, color: biruSedang),
                const SizedBox(width: 8),
                const Expanded(
                  child: Text(

                    'Aturan tugas staf: maksimal $_maxActiveTugas tugas aktif dalam satu waktu.',
                    style: const TextStyle(

                    'Aturan jadwal staf: satu staf hanya dapat mengerjakan satu tugas dalam satu hari, '
                    'termasuk tugas luar kantor. Staf yang sudah memiliki tugas pada rentang tanggal '
                    'yang dipilih tidak dapat ditugaskan.',
                    style: TextStyle(

                      fontSize: AppTypography.caption,
                      color: biruTua,
                      height: 1.35,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }

  Widget _kartuStaf() {
    final tersedia = _daftarStaff.where((staff) {
      return !_stafDipilih.contains(staff['id']) &&
          matchesStaffSearch(staff, _staffSearchController.text);
    }).toList();

    // Rentang tanggal yang dipakai untuk mengecek bentrok jadwal.
    final DateTime? cekMulai = _tanggalMulai;
    final DateTime? cekSelesai = _tanggalSelesai ?? _tanggalMulai;

    return _kartu(
      judul: 'Staf yang Bertugas',
      icon: Icons.groups_rounded,
      children: [
        if (_stafDipilih.isEmpty)
          Text(
            'Belum ada staf dipilih.',
            style: TextStyle(
              color: Colors.grey.shade600,
              fontSize: AppTypography.small,
            ),
          )
        else
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: _stafDipilih.map((uid) {

              final err = widget.modeLihat ? null : _cekBatasKuotaStaff(uid);
              final stats = _hitungKuotaStaff(uid);
              final active = stats['active'] ?? 0;
              final bool locked = _stafTerkunci(uid);
              final bool canRemove = !widget.modeLihat && !locked;
              final chip = Chip(

              final err = widget.modeLihat
                  ? null
                  : _cekBentrokStaff(uid, mulai: cekMulai, selesai: cekSelesai);
              return Chip(

                backgroundColor: err != null
                    ? const Color(0xFFFFEBEE)
                    : const Color(0xFFEAF3FC),
                side: err != null
                    ? BorderSide(color: Colors.red.shade300)
                    : BorderSide.none,
                avatar: !widget.modeLihat && locked
                    ? const Icon(
                        Icons.lock_outline,
                        size: 15,
                        color: biruSedang,
                      )
                    : null,
                label: Text(

                  '${_staffName(uid)} (Aktif $active/$_maxActiveTugas)',

                  err != null
                      ? '${_staffName(uid)} (Jadwal bentrok)'
                      : _staffName(uid),

                  style: TextStyle(
                    fontSize: AppTypography.small,
                    fontWeight: FontWeight.w600,
                    color: err != null ? Colors.red.shade800 : biruTua,
                  ),
                ),
                deleteIcon: canRemove
                    ? const Icon(Icons.close, size: 16)
                    : null,
                onDeleted: canRemove
                    ? () {
                        setState(() {
                          _stafDipilih.remove(uid);
                        });
                      }
                    : null,
              );
              if (!widget.modeLihat && locked) {
                return Tooltip(
                  message:
                      'Staf sudah memulai tugas dan tidak dapat dihapus dari penugasan',
                  child: chip,
                );
              }
              return chip;
            }).toList(),
          ),
        if (!widget.modeLihat) ...[
          const SizedBox(height: 14),
          TextField(
            controller: _staffSearchController,
            onChanged: (_) => setState(() {}),
            decoration: _dekorasi(
              hint: 'Cari nama staf...',
            ).copyWith(prefixIcon: const Icon(Icons.search)),
          ),
          const SizedBox(height: 8),
          if (tersedia.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Text(
                'Tidak ada staf lain yang cocok.',
                style: TextStyle(
                  color: Colors.grey.shade600,
                  fontSize: AppTypography.small,
                ),
              ),
            )
          else
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 320),
              child: ListView(
                shrinkWrap: true,
                children: tersedia.map((staff) {
                  final staffId = staff['id'].toString();

                  final stats = _hitungKuotaStaff(staffId);
                  final int active = stats['active'] ?? 0;
                  final String? alasanPenuh = _cekBatasKuotaStaff(staffId);
                  final bool isFull = alasanPenuh != null;

                  String badgeText = 'Tersedia';
                  Color badgeColor = Colors.green.shade700;
                  if (active >= _maxActiveTugas) {
                    badgeText = 'Penuh (5 Aktif)';
                    badgeColor = Colors.red.shade700;
                  }

                  final Map<String, dynamic>? bentrok = _cariBentrokStaff(
                    staffId,
                    mulai: cekMulai,
                    selesai: cekSelesai,
                  );
                  final String? alasanPenuh = bentrok == null
                      ? null
                      : _pesanBentrok(staffId, bentrok);
                  final bool isFull = alasanPenuh != null;

                  final String badgeText = isFull
                      ? 'Jadwal Bentrok'
                      : 'Tersedia';
                  final Color badgeColor = isFull
                      ? Colors.red.shade700
                      : Colors.green.shade700;

                  final String infoJadwal = bentrok != null
                      ? 'Sudah ada tugas "${bentrok['judul']}" pada '
                            '${_rentangTanggal(bentrok['mulai'] as DateTime, bentrok['selesai'] as DateTime)}'
                      : (cekMulai == null
                            ? 'Pilih tanggal tugas untuk mengecek jadwal'
                            : 'Tidak ada tugas pada tanggal ini');


                  return ListTile(
                    dense: true,
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 4,
                      vertical: 2,
                    ),
                    leading: CircleAvatar(
                      backgroundColor: isFull
                          ? Colors.grey.shade200
                          : const Color(0xFFE2EFFB),
                      child: Icon(
                        Icons.person,
                        color: isFull ? Colors.grey : biruSedang,
                      ),
                    ),
                    title: Row(
                      children: [
                        Expanded(
                          child: Text(
                            (staff['nama'] ?? '-').toString(),
                            style: TextStyle(
                              fontWeight: FontWeight.w600,
                              fontSize: AppTypography.body,
                              color: isFull ? Colors.grey.shade600 : biruTua,
                            ),
                          ),
                        ),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 3,
                          ),
                          decoration: BoxDecoration(
                            color: badgeColor.withOpacity(0.12),
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: Text(
                            badgeText,
                            style: TextStyle(
                              fontSize: AppTypography.caption,
                              fontWeight: FontWeight.bold,
                              color: badgeColor,
                            ),
                          ),
                        ),
                      ],
                    ),
                    subtitle: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if ((staff['jabatan'] ?? '').toString().isNotEmpty)
                          Text((staff['jabatan'] ?? '').toString()),
                        Text(

                          'Aktif: $active/$_maxActiveTugas',

                          infoJadwal,

                          style: TextStyle(
                            fontSize: AppTypography.caption,
                            color: isFull
                                ? Colors.red.shade700
                                : Colors.grey.shade700,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ],
                    ),
                    trailing: Icon(
                      isFull ? Icons.block_rounded : Icons.add_circle_outline,
                      color: isFull ? Colors.red.shade400 : biruSedang,
                    ),
                    onTap: () {
                      if (alasanPenuh != null) {
                        _message(alasanPenuh, error: true);
                        return;
                      }
                      setState(() {
                        _stafDipilih.add(staffId);
                        _staffSearchController.clear();
                      });
                    },
                  );
                }).toList(),
              ),
            ),
        ],
      ],
    );
  }

  Widget _kartuStatusPenugasan() {
    return _kartu(
      judul: 'Status Penugasan',
      icon: Icons.fact_check_rounded,
      children: [
        if (_penugasan.isEmpty)
          Text(
            'Belum ada penugasan.',
            style: TextStyle(
              color: Colors.grey.shade600,
              fontSize: AppTypography.small,
            ),
          )
        else
          ..._penugasan.map((assignment) {
            final data = assignment.data();
            final staffId = (data['staff_id'] ?? '').toString();
            final status = (data['status'] ?? 'pending').toString();

            return Container(
              width: double.infinity,
              margin: const EdgeInsets.only(bottom: 10),
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: const Color(0xFFF7F9FC),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: abuBorder),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      const CircleAvatar(
                        radius: 14,
                        backgroundColor: Color(0xFFE2EFFB),
                        child: Icon(Icons.person, size: 16, color: biruSedang),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          _staffName(staffId),
                          style: const TextStyle(
                            fontWeight: FontWeight.w700,
                            color: biruTua,
                          ),
                        ),
                      ),
                      _Badge(
                        text: (status == 'dihentikan' ? 'pending' : status)
                            .toUpperCase(),
                        color: _statusColor(status),
                      ),
                    ],
                  ),
                  ..._hasilPenugasan(assignment.id, data),
                  if (status != 'dihentikan' && status != 'disetujui') ...[
                    const SizedBox(height: 16),
                    SizedBox(
                      height: 46,
                      child: OutlinedButton.icon(
                        onPressed: () => _hentikanPenugasan(assignment.id),
                        style: OutlinedButton.styleFrom(
                          foregroundColor: const Color(0xFFB42318),
                          side: const BorderSide(color: Color(0xFFB42318)),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                        ),
                        icon: const Icon(Icons.stop_circle_outlined, size: 19),
                        label: const Text(
                          'Hentikan Tugas',
                          style: TextStyle(fontWeight: FontWeight.bold),
                        ),
                      ),
                    ),
                  ],
                  if (status == 'dihentikan') ...[
                    const SizedBox(height: 12),
                    Text(
                      'Alasan penghentian: ${data['alasan_penghentian'] ?? '-'}',
                      style: const TextStyle(
                        color: Color(0xFFB42318),
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    if ((data['bukti_penghentian_path'] ?? '')
                        .toString()
                        .trim()
                        .isNotEmpty) ...[
                      const SizedBox(height: 10),
                      OutlinedButton.icon(
                        style: OutlinedButton.styleFrom(
                          minimumSize: const Size(0, 44),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(10),
                          ),
                        ),
                        onPressed: () {
                          final p = (data['bukti_penghentian_path'] ?? '')
                              .toString()
                              .trim();
                          final fName = p.split('/').last;
                          StaffAdminApi.openInAppFilePreview(
                            context,
                            namaFile: fName.isNotEmpty
                                ? fName
                                : 'Dokumen_Penghentian.pdf',
                            path: p,
                            assignmentId: assignment.id,
                            tugasId: widget.tugasId,
                            kind: 'penghentian',
                          );
                        },
                        icon: const Icon(Icons.attach_file, size: 18),
                        label: Text(
                          'Lihat Dokumen Penghentian (${(data['bukti_penghentian_path'] ?? '').toString().split('/').last.replaceFirst(RegExp(r'^\d{10,}_'), '')})',
                        ),
                      ),
                    ],
                    const SizedBox(height: 10),
                    ElevatedButton.icon(
                      style: ElevatedButton.styleFrom(
                        minimumSize: const Size(0, 46),
                        backgroundColor: biruSedang,
                        foregroundColor: Colors.white,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                      onPressed: () => _mulaiUlangPenugasan(assignment.id),
                      icon: const Icon(Icons.restart_alt, size: 19),
                      label: const Text(
                        'Mulai Ulang Tugas',
                        style: TextStyle(fontWeight: FontWeight.bold),
                      ),
                    ),
                  ],
                ],
              ),
            );
          }),
      ],
    );
  }

  InputDecoration _dekorasi({required String hint}) {
    return InputDecoration(
      hintText: hint,
      hintStyle: TextStyle(
        color: Colors.grey.shade500,
        fontSize: AppTypography.body,
      ),
      filled: true,
      fillColor: const Color(0xFFF7F9FC),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide.none,
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: const BorderSide(color: abuBorder),
      ),
      disabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: const BorderSide(color: abuBorder),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: const BorderSide(color: biruSedang, width: 1.5),
      ),
    );
  }
}

class _LabelForm extends StatelessWidget {
  final String label;

  const _LabelForm({required this.label});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),

      child: Text(
        label,

        style: const TextStyle(
          fontWeight: FontWeight.w700,

          color: Color(0xFF303846),

          fontSize: AppTypography.body,
        ),
      ),
    );
  }
}

class _TimeBox extends StatelessWidget {
  final String label;

  final IconData icon;

  final VoidCallback? onTap;

  const _TimeBox({
    required this.label,

    required this.icon,

    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,

      borderRadius: BorderRadius.circular(12),

      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 14),

        decoration: BoxDecoration(
          color: const Color(0xFFF7F9FC),

          borderRadius: BorderRadius.circular(12),

          border: Border.all(color: const Color(0xFFE1E5F0)),
        ),

        child: Row(
          children: [
            Icon(icon, size: 18, color: AppPalette.blue),

            const SizedBox(width: 8),

            Expanded(
              child: Text(
                label,

                overflow: TextOverflow.ellipsis,

                style: const TextStyle(fontSize: AppTypography.small),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Badge extends StatelessWidget {
  final String text;

  final Color color;

  const _Badge({required this.text, required this.color});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),

      decoration: BoxDecoration(
        color: color.withOpacity(.1),

        borderRadius: BorderRadius.circular(9),
      ),

      child: Text(
        text,

        style: TextStyle(
          color: color,

          fontSize: AppTypography.caption,

          fontWeight: FontWeight.bold,
        ),
      ),
    );
  }
}

class _RevisionDialog extends StatefulWidget {
  const _RevisionDialog({this.catatanAwal = '', this.isEdit = false});

  final String catatanAwal;
  final bool isEdit;

  @override
  State<_RevisionDialog> createState() => _RevisionDialogState();
}

class _RevisionDialogState extends State<_RevisionDialog> {
  late final TextEditingController _controller;

  PlatformFile? _file;
  Uint8List? _fileBytes;
  String? _fileError;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.catatanAwal);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _pilihFile() async {
    try {
      final result = await FilePicker.pickFile(
        type: FileType.custom,
        allowedExtensions: const ['pdf', 'jpg', 'jpeg', 'png', 'docx'],
      );

      if (result != null) {
        final b = await result.readAsBytes();
        if (!mounted) return;
        setState(() {
          _file = result;
          _fileBytes = b;
          _fileError = null;
        });
      }
    } catch (e) {
      if (!mounted) return;
      setState(() => _fileError = 'Gagal membaca file: $e');
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
      title: Text(
        widget.isEdit ? 'Edit Catatan & Dokumen Revisi' : 'Minta Revisi Tugas',
        style: const TextStyle(
          color: AppPalette.navy,
          fontWeight: FontWeight.bold,
        ),
      ),
      content: SizedBox(
        width: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextField(
              controller: _controller,
              maxLines: 3,
              decoration: InputDecoration(
                labelText: 'Catatan revisi (wajib)',
                hintText: 'Tuliskan bagian yang perlu diperbaiki oleh staff...',
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
            ),
            const SizedBox(height: 12),
            InkWell(
              onTap: _pilihFile,
              borderRadius: BorderRadius.circular(12),
              child: Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 12,
                ),
                decoration: BoxDecoration(
                  color: const Color(0xFFF0F6FF),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: AppPalette.blue.withOpacity(0.35)),
                ),
                child: Row(
                  children: [
                    const Icon(
                      Icons.upload_file_rounded,
                      color: AppPalette.blue,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        _file?.name ?? 'Lampirkan dokumen revisi (opsional)',
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: _file != null
                              ? FontWeight.w600
                              : FontWeight.normal,
                          color: AppPalette.navy,
                        ),
                      ),
                    ),
                    if (_file != null)
                      IconButton(
                        icon: const Icon(Icons.close, size: 18),
                        padding: EdgeInsets.zero,
                        constraints: const BoxConstraints(),
                        onPressed: () => setState(() {
                          _file = null;
                          _fileBytes = null;
                        }),
                      ),
                  ],
                ),
              ),
            ),
            if (_fileError != null) ...[
              const SizedBox(height: 6),
              Text(
                _fileError!,
                style: TextStyle(color: Colors.red.shade700, fontSize: 12),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Batal'),
        ),
        FilledButton(
          style: FilledButton.styleFrom(backgroundColor: AppPalette.blue),
          onPressed: () {
            if (_controller.text.trim().isEmpty) return;
            Navigator.pop(context, {
              'catatan': _controller.text.trim(),
              'file': _file,
              'bytes': _fileBytes,
              'fileName': _file?.name,
              'extension': _file?.extension,
            });
          },
          child: Text(widget.isEdit ? 'Simpan Perubahan' : 'Kirim Revisi'),
        ),
      ],
    );
  }
}
