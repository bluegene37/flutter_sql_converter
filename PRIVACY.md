<!-- Gene - Dec, 5, 2026: add Privacy Policy for MagicSoftSQL (Microsoft Store submission requirement) -->
# Privacy Policy for MagicSoftSQL

**Publisher:** [genexis.dev](https://genexis.dev)  
**Hosted Policy URL:** [https://genexis.dev/privacy](https://genexis.dev/privacy)  
**Effective Date:** December 5, 2026  
**Last Updated:** December 5, 2026

**MagicSoftSQL** is a desktop workbench for analyzing Magic / UniPaaS / XPA XML repositories, converting programs into Microsoft SQL Server (T-SQL) queries, and exploring database schema relationships. We respect your privacy and designed the application to process your files locally on your own computer.

## 1. Data Collection & Telemetry
- **No personal data collection:** MagicSoftSQL does **not** collect, transmit, sell, or share personal information, XML source files, generated SQL queries, usage analytics, crash reports, advertising identifiers, or telemetry with the developer or any third party.
- **No accounts or tracking:** The application requires no user registration and contains no third-party tracking SDKs or advertisements.

## 2. Local Storage Only
All parsing, conversion, and workspace state remains strictly on your local machine:
- **XML & Schema Processing:** Selected UniPaaS / Magic / XPA XML folders, `DataSources.xml`, `Comps.xml`, and `Models.xml` files are read locally from directories you explicitly choose and processed on-device via our Dart and native Rust XML scanners.
- **Local Cache & Preferences:** Parsed program lists, schema relationship indexes, and your chosen source directory path are cached locally on your device using OS-managed application storage (`SharedPreferences` and local application cache files) to speed up startup.
- **SQL Exports:** Generated T-SQL scripts are copied to your clipboard or written to `.sql` files only when you explicitly click **Copy** or **Export**.

## 3. Network Access & External Connections
- **Software updates:**
  - **Microsoft Store builds:** All updates are delivered and managed exclusively by the Microsoft Store; external update checks are disabled.
  - **Direct GitHub Releases builds:** Checks the public GitHub Releases API (`api.github.com`) at most once every 24 hours (or when manually requested) to compare the installed app version against the latest public release tag. No personal or system identifiers are transmitted beyond a standard HTTP User-Agent (`MagicSoftSQL/<version>`).
- **Font assets:** On initial launch when online, the UI font loader (`google_fonts`) may request standard open-source typography files (`Inter`, `Outfit`, `Fira Code`), falling back to built-in system fonts when offline. No user data is sent with font requests.

## 4. Data Retention & Deletion
You retain full control over all locally cached files. You may switch or clear your workspace folder at any time inside the app, clear local application cache/preferences, or uninstall MagicSoftSQL to remove local application data.

## 5. Contact & Support
You can view the live hosted version of this policy at [https://genexis.dev/privacy](https://genexis.dev/privacy). If you have questions about this privacy policy or MagicSoftSQL, contact `support@genexis.dev` or open an issue on the project repository:  
[https://github.com/bluegene37/flutter_sql_converter/issues](https://github.com/bluegene37/flutter_sql_converter/issues)
