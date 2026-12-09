# SIMTAS – Sistem Informasi Manajemen Tugas dan Staf (Kominfo)

Aplikasi penugasan staf berbasis **Flutter** (Android & Web) dengan backend:

| Komponen                    | Fungsi                                                                                                                      |
| --------------------------- | --------------------------------------------------------------------------------------------------------------------------- |
| **Firebase Authentication** | Login. Pengguna masuk memakai **NIP** (angka); di balik layar dipetakan ke email `NIP@simtas.internal`                      |
| **Cloud Firestore**         | Data pengguna, tugas, penugasan, laporan kendala, riwayat                                                                   |
| **Supabase Storage**        | Penyimpanan file hasil/revisi/bukti (bucket privat `file-tugas`)                                                            |
| **Supabase Edge Functions** | `staff-admin` (kelola akun staf, reset password, kirim email) dan `get-assignment-file-url` (membuat tautan file sementara) |

> **Catatan:** folder `functions/` (Cloud Functions Firebase) adalah sisa versi lama. Kode Flutter tidak
> memanggilnya, karena fungsinya sudah digantikan Edge Function Supabase. Jadi **tidak perlu** `firebase deploy --only functions`
> dan Firebase cukup di paket gratis (Spark).

---

## 1. Prasyarat

- [Flutter SDK](https://docs.flutter.dev/get-started/install) (Dart `^3.11.0`)
- [Firebase CLI](https://firebase.google.com/docs/cli) dan [FlutterFire CLI](https://firebase.flutter.dev/docs/cli) (`dart pub global activate flutterfire_cli`)
- [Supabase CLI](https://supabase.com/docs/guides/cli) (atau `npx supabase ...`)
- Akun Google (Firebase) dan akun Supabase
- Akun layanan email **Brevo** atau **Resend** (untuk email lupa password)

> **Windows PowerShell lama** tidak mendukung `&&`. Jalankan perintah satu per satu.

## 2. Mencoba aplikasi secara lokal

```bash
flutter pub get
flutter run -d chrome
```

Tanpa langkah 3–5 di bawah, aplikasi akan memakai backend bawaan pengembang. Untuk produksi, siapkan backend sendiri.

## 3. Setup Firebase (milik Kominfo)

1. Buat project di [Firebase Console](https://console.firebase.google.com).
2. **Authentication → Sign-in method → Email/Password**: aktifkan.
3. **Firestore Database**: buat database.
4. Hubungkan aplikasi (menimpa `lib/firebase_options.dart`, `android/app/google-services.json`, `.firebaserc`):
   ```bash
   firebase login
   flutterfire configure
   ```
5. Deploy aturan keamanan Firestore:
   ```bash
   firebase deploy --only firestore:rules
   ```
6. Buat **service account**: Project settings → Service accounts → _Generate new private key_. Simpan file JSON-nya,
   lalu ubah ke base64 untuk langkah 4:
   - Windows (PowerShell): `[Convert]::ToBase64String([IO.File]::ReadAllBytes("service-account.json"))`
   - Linux/macOS: `base64 -w0 service-account.json`

   **Jangan pernah menyimpan file service account ke Git.**

## 4. Setup Supabase (milik Kominfo)

1. Buat project di [Supabase](https://supabase.com/dashboard).
2. **Storage → New bucket**: nama persis **`file-tugas`**, set **Private**.
3. Hubungkan CLI ke project:
   ```bash
   supabase login
   supabase link --project-ref <PROJECT_REF>
   ```
4. Isi secret Edge Function:
   ```bash
   supabase secrets set FIREBASE_PROJECT_ID=<id project firebase>
   supabase secrets set FIREBASE_SERVICE_ACCOUNT_B64=<hasil base64 langkah 3.6>
   # Email: pilih salah satu
   supabase secrets set BREVO_API_KEY=<api key> BREVO_FROM=<email pengirim terverifikasi>
   # atau
   supabase secrets set RESEND_API_KEY=<api key> RESEND_FROM="SIMTAS Kominfo <noreply@domain-anda.id>"
   ```
   `SUPABASE_URL` dan `SUPABASE_SERVICE_ROLE_KEY` sudah tersedia otomatis.
5. Deploy kedua fungsi. Keduanya memakai token Firebase (bukan token Supabase), jadi **Verify JWT harus mati**:
   ```bash
   supabase functions deploy staff-admin --no-verify-jwt
   supabase functions deploy get-assignment-file-url --no-verify-jwt
   ```

## 5. Arahkan aplikasi ke Supabase milik Kominfo

Ganti URL project dan _publishable (anon) key_ Supabase. Cari semua lokasinya:

```bash
grep -rn "uxdloenucntsmcviskfo" lib
grep -rn "sb_publishable_" lib
```

File yang terdampak antara lain `lib/main.dart`, `lib/services/staff_admin_api.dart`,
`lib/services/supabase_storage_service.dart`, `lib/services/riwayat_file_service.dart`,
`lib/pages/staff/tugas_detail_page.dart`, `lib/tugas/detail_tugas_admin_page.dart`, dan `lib/services/auth_service.dart`.
(Di PowerShell, gunakan `Select-String -Path lib\*.dart -Pattern "uxdloenucntsmcviskfo" -Recurse` atau fitur _Find in Files_ VS Code.)

Key yang tertanam di aplikasi adalah key klien yang memang bersifat publik. **Service role key** dan **service account Firebase**
tidak boleh masuk ke kode atau Git.

## 6. Membuat akun Admin pertama

Tidak ada halaman registrasi. Admin pertama dibuat manual:

1. **Firebase Console → Authentication → Add user**
   - Email: `<NIP_ADMIN>@simtas.internal` (contoh: `198001012005011001@simtas.internal`)
   - Password: pilih password awal
2. Salin **UID** user tersebut.
3. **Firestore → Start collection `users` → Document ID = UID** dengan field minimal:

   | Field              | Nilai                        |
   | ------------------ | ---------------------------- |
   | `uid`              | UID yang sama                |
   | `nip`              | NIP admin                    |
   | `nama`             | Nama admin                   |
   | `email`            | `<NIP>@simtas.internal`      |
   | `jabatan`          | Jabatan                      |
   | `no_hp`            | Nomor HP (boleh kosong `""`) |
   | `role`             | `Admin`                      |
   | `status_pekerjaan` | `tersedia`                   |
   | `foto_base64`      | `""`                         |

   (Rujukan struktur: `lib/models/user_model.dart` dan `firestore.rules`.)

4. Login ke aplikasi memakai **NIP** tersebut, lalu tambahkan staf lewat menu **Kelola Staff**.

## 7. Build rilis

```bash
flutter build apk --release        # Android: build/app/outputs/flutter-apk/app-release.apk
flutter build web --release        # Web: folder build/web
```

- Untuk Play Store, ganti `applicationId` (`com.example.app_penugasan_kominfo`) di `android/app/build.gradle.kts`
  dan siapkan keystore penandatanganan.
- Untuk versi web, tambahkan domain hosting ke **Firebase Auth → Settings → Authorized domains**.

## 8. Pemecahan masalah

| Gejala                                       | Kemungkinan penyebab / solusi                                                                                                                                                                                         |
| -------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Banyak error merah di editor setelah _clone_ | Jalankan `flutter pub get`                                                                                                                                                                                            |
| Login gagal                                  | Email/Password belum aktif, atau dokumen `users/{uid}` belum ada / `role` salah                                                                                                                                       |
| Query Firestore meminta _index_              | Klik tautan di pesan error untuk membuat composite index                                                                                                                                                              |
| File tidak bisa dibuka                       | Cek bucket `file-tugas`, deploy `get-assignment-file-url`, dan secret `FIREBASE_PROJECT_ID`                                                                                                                           |
| Kelola staf / reset password gagal           | Cek deploy `staff-admin` (`--no-verify-jwt`) dan secret `FIREBASE_SERVICE_ACCOUNT_B64`                                                                                                                                |
| Email lupa password tidak terkirim           | Cek `BREVO_API_KEY`+`BREVO_FROM` atau `RESEND_API_KEY`+`RESEND_FROM`                                                                                                                                                  |
| Upload file gagal                            | Pastikan bucket benar dan URL/key Supabase sudah diganti (langkah 5). Aplikasi punya jalur cadangan lewat sesi admin; bila tetap gagal, periksa pengaturan _Third-party Auth_ Firebase di Supabase dan policy Storage |
| Peringatan `RenderFlex overflowed`           | Hanya peringatan tampilan di mode debug, tidak memengaruhi fungsi                                                                                                                                                     |

## 9. Struktur proyek

```
lib/            Kode aplikasi Flutter (pages, services, tugas, widgets, theme, models)
supabase/       Edge Function: staff-admin, get-assignment-file-url
firestore.rules Aturan keamanan Firestore
functions/      (Legacy) Cloud Functions Firebase, tidak dipakai aplikasi
android/ web/   Konfigurasi platform
```
