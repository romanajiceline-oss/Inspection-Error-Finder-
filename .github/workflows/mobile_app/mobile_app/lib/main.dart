import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:file_picker/file_picker.dart';
import 'package:image_picker/image_picker.dart';

void main() {
  runApp(const InspectionScannerApp());
}

// Replace with your deployed backend URL (e.g., https://your-backend.onrender.com)
const String kBackendUrl = "https://YOUR_BACKEND_URL_HERE";

class InspectionScannerApp extends StatelessWidget {
  const InspectionScannerApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Inspection Report Scanner',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorSchemeSeed: Colors.blue,
        useMaterial3: true,
      ),
      home: const ScannerHomePage(),
    );
  }
}

class ScannerHomePage extends StatefulWidget {
  const ScannerHomePage({super.key});

  @override
  State<ScannerHomePage> createState() => _ScannerHomePageState();
}

class _ScannerHomePageState extends State<ScannerHomePage> {
  final ImagePicker _picker = ImagePicker();
  final List<PlatformFile> _selectedFiles = [];
  bool _isScanning = false;
  String _statusText = "Select PDF or photo reports to scan.";
  int _totalPages = 0;
  List<dynamic> _errorPages = [];

  Future<void> _pickFiles() async {
    try {
      final res = await FilePicker.pickFiles(
        allowMultiple: true,
        type: FileType.custom,
        allowedExtensions: ['pdf', 'jpg', 'jpeg', 'png'],
        withData: kIsWeb,
      );
      if (res != null && res.files.isNotEmpty) {
        setState(() {
          _selectedFiles.addAll(res.files);
          _statusText = "${_selectedFiles.length} file(s) selected.";
        });
      }
    } catch (e) {
      setState(() {
        _statusText = "File selection error: $e";
      });
    }
  }

  Future<void> _takePhoto() async {
    try {
      final XFile? photo = await _picker.pickImage(
        source: ImageSource.camera,
        imageQuality: 92,
      );
      if (photo != null) {
        final bytes = await photo.readAsBytes();
        setState(() {
          _selectedFiles.add(
            PlatformFile(
              name: photo.name.isNotEmpty ? photo.name : "camera_report.jpg",
              size: bytes.length,
              path: photo.path,
              bytes: bytes,
            ),
          );
          _statusText = "${_selectedFiles.length} file(s) selected.";
        });
      }
    } catch (e) {
      setState(() {
        _statusText = "Camera error: $e";
      });
    }
  }

  void _clearSelection() {
    setState(() {
      _selectedFiles.clear();
      _statusText = "Selection cleared.";
    });
  }

  void _resetAll() {
    setState(() {
      _selectedFiles.clear();
      _errorPages = [];
      _totalPages = 0;
      _isScanning = false;
      _statusText = "Select PDF or photo reports to scan.";
    });
  }

  Future<void> _scanBatch() async {
    if (_selectedFiles.isEmpty) return;

    if (kBackendUrl.contains("YOUR_BACKEND_URL_HERE")) {
      setState(() {
        _statusText = "Set kBackendUrl in main.dart before scanning.";
      });
      return;
    }

    setState(() {
      _isScanning = true;
      _statusText = "Scanning...";
      _errorPages = [];
    });

    try {
      final uri = Uri.parse("$kBackendUrl/scan-batch");
      final request = http.MultipartRequest("POST", uri);

      for (final f in _selectedFiles) {
        if (f.bytes != null) {
          request.files.add(
            http.MultipartFile.fromBytes("files", f.bytes!, filename: f.name),
          );
        } else if (f.path != null) {
          request.files.add(
            await http.MultipartFile.fromPath("files", f.path!, filename: f.name),
          );
        }
      }

      final streamed = await request.send();
      final body = await streamed.stream.bytesToString();

      if (streamed.statusCode == 200) {
        final data = jsonDecode(body) as Map<String, dynamic>;
        final pages = (data["error_pages"] as List<dynamic>? ?? []);
        setState(() {
          _totalPages = data["total_pages_scanned"] ?? 0;
          _errorPages = pages;
          _statusText =
              "SCAN COMPLETE — $_totalPages page(s) scanned, ${pages.length} error page(s).";
        });
      } else {
        setState(() {
          _statusText = "Scan failed (HTTP ${streamed.statusCode}).";
        });
      }
    } catch (e) {
      setState(() {
        _statusText = "Scan error: $e";
      });
    } finally {
      setState(() {
        _isScanning = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text("Inspection Report Scanner"),
        actions: [
          IconButton(
            onPressed: _isScanning ? null : _resetAll,
            icon: const Icon(Icons.refresh),
            tooltip: "Reset",
          ),
        ],
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(12),
            child: Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                ElevatedButton.icon(
                  onPressed: _isScanning ? null : _pickFiles,
                  icon: const Icon(Icons.upload_file),
                  label: const Text("Choose Files"),
                ),
                if (!kIsWeb)
                  OutlinedButton.icon(
                    onPressed: _isScanning ? null : _takePhoto,
                    icon: const Icon(Icons.camera_alt),
                    label: const Text("Camera"),
                  ),
                FilledButton.icon(
                  onPressed: (_isScanning || _selectedFiles.isEmpty)
                      ? null
                      : _scanBatch,
                  icon: const Icon(Icons.fact_check),
                  label: const Text("Scan"),
                ),
                TextButton.icon(
                  onPressed: (_isScanning || _selectedFiles.isEmpty)
                      ? null
                      : _clearSelection,
                  icon: const Icon(Icons.clear),
                  label: const Text("Clear"),
                ),
              ],
            ),
          ),
          if (_selectedFiles.isNotEmpty)
            SizedBox(
              height: 40,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 12),
                itemCount: _selectedFiles.length,
                separatorBuilder: (_, __) => const SizedBox(width: 6),
                itemBuilder: (_, i) => Chip(label: Text(_selectedFiles[i].name)),
              ),
            ),
          if (_isScanning) const LinearProgressIndicator(),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            child: Align(
              alignment: Alignment.centerLeft,
              child: Text(
                _statusText,
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
            ),
          ),
          const Divider(height: 1),
          Expanded(
            child: _errorPages.isEmpty
                ? Center(
                    child: Text(
                      _totalPages == 0
                          ? "No error pages displayed yet."
                          : "All $_totalPages scanned page(s) passed.",
                    ),
                  )
                : ListView.builder(
                    itemCount: _errorPages.length,
                    itemBuilder: (context, index) {
                      final page = _errorPages[index] as Map<String, dynamic>;
                      final errs = (page["errors"] as List<dynamic>? ?? []);
                      final b64 = page["marked_image_base64"] as String?;
                      final imgBytes = b64 != null ? base64Decode(b64) : null;

                      return Card(
                        margin: const EdgeInsets.all(10),
                        child: Padding(
                          padding: const EdgeInsets.all(12),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                "${page["report_name"]} — Page ${page["page_number"]}",
                                style: const TextStyle(
                                  fontSize: 16,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                              if (imgBytes != null) ...[
                                const SizedBox(height: 8),
                                Image.memory(imgBytes, fit: BoxFit.contain),
                              ],
                              const SizedBox(height: 8),
                              ...errs.map((e) {
                                final errMap = e as Map<String, dynamic>;
                                return ListTile(
                                  dense: true,
                                  contentPadding: EdgeInsets.zero,
                                  leading: const Icon(
                                    Icons.error,
                                    color: Colors.red,
                                  ),
                                  title: Text(
                                    "${errMap["dimension_label"]} [${errMap["error_type"]}]",
                                  ),
                                  subtitle: Text(
                                    "MIN: ${errMap["min_value"] ?? '-'} | "
                                    "MAX: ${errMap["max_value"] ?? '-'} | "
                                    "Blue Reading: ${errMap["operator_reading"] ?? 'MISSING'}",
                                  ),
                                );
                              }),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}
