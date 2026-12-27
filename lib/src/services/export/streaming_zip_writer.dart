import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart' show getCrc32;
import 'package:reaprime/src/services/export/deflated_segment.dart';

class ZipWriteException implements Exception {
  final String message;
  const ZipWriteException(this.message);

  @override
  String toString() => 'ZipWriteException: $message';
}

class StreamingZipWriter {
  static const int maxZip32 = 0xFFFFFFFF;
  static const int _maxZip16 = 0xFFFF;

  final File _file;
  final RandomAccessFile _raf;
  final int _compressionLevel;
  final int? _maxFilenameBytes;
  final int? _maxEntryCount;
  final int? _maxEntryUncompressedBytes;
  final int? _maxTotalUncompressedBytes;
  final int _maxArchiveBytes;

  int _offset = 0;
  int _entryCount = 0;
  int _totalUncompressed = 0;
  bool _closed = false;
  bool _aborted = false;

  final List<_CdEntry> _centralDirectory = [];

  StreamingZipWriter._(
    this._file,
    this._raf,
    this._compressionLevel,
    this._maxFilenameBytes,
    this._maxEntryCount,
    this._maxEntryUncompressedBytes,
    this._maxTotalUncompressedBytes,
    this._maxArchiveBytes,
  );

  static Future<StreamingZipWriter> create({
    required File destination,
    int compressionLevel = 1,
    int? maxFilenameBytes,
    int? maxEntryCount,
    int? maxEntryUncompressedBytes,
    int? maxTotalUncompressedBytes,
    int? maxArchiveBytes,
  }) async {
    final raf = await destination.open(mode: FileMode.write);
    return StreamingZipWriter._(
      destination,
      raf,
      compressionLevel,
      maxFilenameBytes,
      maxEntryCount,
      maxEntryUncompressedBytes,
      maxTotalUncompressedBytes,
      maxArchiveBytes ?? maxZip32,
    );
  }

  File get file => _file;

  int get _archiveLimit =>
      _maxArchiveBytes > maxZip32 ? maxZip32 : _maxArchiveBytes;

  ZipEntrySink addEntry(String name) {
    if (_closed || _aborted) {
      throw const ZipWriteException('The ZIP writer is already closed.');
    }
    final nameBytes = Uint8List.fromList(utf8.encode(name));
    if (nameBytes.length > _maxZip16) {
      throw ZipWriteException('ZIP entry name is too long: $name');
    }
    final maxFilenameBytes = _maxFilenameBytes;
    if (maxFilenameBytes != null && nameBytes.length > maxFilenameBytes) {
      throw ZipWriteException('ZIP entry name is too long: $name');
    }
    if (_entryCount >= _maxZip16) {
      throw const ZipWriteException('Too many ZIP entries.');
    }
    final maxEntryCount = _maxEntryCount;
    if (maxEntryCount != null && _entryCount >= maxEntryCount) {
      throw const ZipWriteException('Too many ZIP entries.');
    }

    final localHeaderOffset = _offset;
    final headerLen = 30 + nameBytes.length;
    if (_offset + headerLen > _archiveLimit) {
      throw const ZipWriteException(
        'Export exceeds the 4 GiB ZIP limit; use selected-section export.',
      );
    }

    final now = DateTime.now();
    final time = _dosTime(now);
    final date = _dosDate(now);
    final buf = BytesBuilder(copy: false);
    _writeUint32(buf, 0x04034b50);
    _writeUint16(buf, 20);
    _writeUint16(buf, 0x0808);
    _writeUint16(buf, 8);
    _writeUint16(buf, time);
    _writeUint16(buf, date);
    _writeUint32(buf, 0);
    _writeUint32(buf, 0);
    _writeUint32(buf, 0);
    _writeUint16(buf, nameBytes.length);
    _writeUint16(buf, 0);
    buf.add(nameBytes);
    _raf.writeFromSync(buf.takeBytes());
    _offset += headerLen;

    final entry = _EntryState(localHeaderOffset, nameBytes, time, date);
    _entryCount++;
    return ZipEntrySink._(this, entry);
  }

  Future<void> writeFile(File source, String entryName) async {
    final sourceRaf = await source.open(mode: FileMode.read);
    try {
      final entry = addEntry(entryName);
      final chunkSize = 1024 * 1024;
      while (true) {
        final chunk = sourceRaf.readSync(chunkSize);
        if (chunk.isEmpty) break;
        entry.write(chunk);
      }
      entry.close();
    } finally {
      await sourceRaf.close();
    }
  }

  Future<void> close() async {
    if (_closed || _aborted) return;
    _closed = true;

    final cdOffset = _offset;
    final cd = BytesBuilder(copy: false);
    for (final entry in _centralDirectory) {
      _writeCdEntry(cd, entry);
    }
    final cdBytes = cd.takeBytes();
    if (_offset + cdBytes.length + 22 > _archiveLimit) {
      throw const ZipWriteException(
        'Export exceeds the 4 GiB ZIP limit; use selected-section export.',
      );
    }
    _raf.writeFromSync(cdBytes);
    _offset += cdBytes.length;

    final eocd = BytesBuilder(copy: false);
    _writeUint32(eocd, 0x06054b50);
    _writeUint16(eocd, 0);
    _writeUint16(eocd, 0);
    _writeUint16(eocd, _entryCount);
    _writeUint16(eocd, _entryCount);
    _writeUint32(eocd, cdBytes.length);
    _writeUint32(eocd, cdOffset);
    _writeUint16(eocd, 0);
    _raf.writeFromSync(eocd.takeBytes());

    await _raf.close();
  }

  Future<void> abort() async {
    if (_aborted) return;
    _aborted = true;
    _closed = true;
    try {
      await _raf.close();
    } catch (_) {}
    try {
      if (await _file.exists()) await _file.delete();
    } catch (_) {}
  }

  void _registerEntry(_EntryState entry, {required int compressedSize}) {
    entry.compressedSize = compressedSize;
    _centralDirectory.add(
      _CdEntry(
        name: entry.nameBytes,
        localHeaderOffset: entry.localHeaderOffset,
        crc32: entry.crc32,
        compressedSize: compressedSize,
        uncompressedSize: entry.uncompressedSize,
        time: entry.time,
        date: entry.date,
      ),
    );
  }

  void _writeCdEntry(BytesBuilder out, _CdEntry e) {
    _writeUint32(out, 0x02014b50);
    _writeUint16(out, 0x031E);
    _writeUint16(out, 20);
    _writeUint16(out, 0x0808);
    _writeUint16(out, 8);
    _writeUint16(out, e.time);
    _writeUint16(out, e.date);
    _writeUint32(out, e.crc32);
    _writeUint32(out, e.compressedSize);
    _writeUint32(out, e.uncompressedSize);
    _writeUint16(out, e.name.length);
    _writeUint16(out, 0);
    _writeUint16(out, 0);
    _writeUint16(out, 0);
    _writeUint16(out, 0);
    _writeUint32(out, 0);
    _writeUint32(out, e.localHeaderOffset);
    out.add(e.name);
  }

  void _writeBytes(Uint8List bytes) {
    _raf.writeFromSync(bytes);
    _offset += bytes.length;
  }

  void _writeDescriptor(_EntryState entry) {
    final buf = BytesBuilder(copy: false);
    _writeUint32(buf, 0x08074b50);
    _writeUint32(buf, entry.crc32);
    _writeUint32(buf, entry.compressedSize);
    _writeUint32(buf, entry.uncompressedSize);
    if (_offset + buf.length > _archiveLimit) {
      throw const ZipWriteException(
        'Export exceeds the 4 GiB ZIP limit; use selected-section export.',
      );
    }
    _writeBytes(buf.takeBytes());
  }

  static void _writeUint16(BytesBuilder b, int value) {
    b.addByte(value & 0xFF);
    b.addByte((value >> 8) & 0xFF);
  }

  static void _writeUint32(BytesBuilder b, int value) {
    b.addByte(value & 0xFF);
    b.addByte((value >> 8) & 0xFF);
    b.addByte((value >> 16) & 0xFF);
    b.addByte((value >> 24) & 0xFF);
  }

  static int _dosTime(DateTime dt) =>
      ((dt.hour & 0x1F) << 11) |
      ((dt.minute & 0x3F) << 5) |
      ((dt.second ~/ 2) & 0x1F);

  static int _dosDate(DateTime dt) =>
      (((dt.year - 1980) & 0x7F) << 9) |
      ((dt.month & 0x0F) << 5) |
      (dt.day & 0x1F);
}

class _EntryState {
  final int localHeaderOffset;
  final Uint8List nameBytes;
  final int time;
  final int date;

  int crc32 = 0;
  int uncompressedSize = 0;
  int compressedSize = 0;

  _EntryState(this.localHeaderOffset, this.nameBytes, this.time, this.date);
}

class _CdEntry {
  final Uint8List name;
  final int localHeaderOffset;
  final int crc32;
  final int compressedSize;
  final int uncompressedSize;
  final int time;
  final int date;

  _CdEntry({
    required this.name,
    required this.localHeaderOffset,
    required this.crc32,
    required this.compressedSize,
    required this.uncompressedSize,
    required this.time,
    required this.date,
  });
}

class ZipEntrySink {
  static final _emptyFinalBlock = Uint8List.fromList(const [0x03, 0x00]);

  final StreamingZipWriter _writer;
  final _EntryState _entry;

  RawZLibFilter? _filter;

  bool _closed = false;

  ZipEntrySink._(this._writer, this._entry);

  void write(Uint8List bytes) {
    _admit(bytes.length);
    if (bytes.isEmpty) return;
    _entry.crc32 = getCrc32(bytes, _entry.crc32);
    final filter = _filter ??= _newFilter();
    filter.process(bytes, 0, bytes.length);
    while (true) {
      final chunk = filter.processed(flush: false);
      if (chunk == null) break;
      _writeCompressed(chunk);
    }
  }

  void writeDeflated(DeflatedSegment segment) {
    _admit(segment.uncompressedLength);
    _entry.crc32 = combineCrc32(
      _entry.crc32,
      segment.crc32,
      segment.uncompressedLength,
    );
    final filter = _filter;
    if (filter != null) {
      _writeCompressed(DeflatedSegment.drainFilter(filter));
      _filter = null;
    }
    _writeCompressed(segment.bytes);
  }

  void close() {
    if (_closed) return;
    _closed = true;
    final filter = _filter;
    _writeCompressed(
      filter == null
          ? _emptyFinalBlock
          : DeflatedSegment.drainFilter(filter, end: true),
    );
    _writer._registerEntry(_entry, compressedSize: _entry.compressedSize);
    _writer._writeDescriptor(_entry);
  }

  RawZLibFilter _newFilter() =>
      RawZLibFilter.deflateFilter(raw: true, level: _writer._compressionLevel);

  void _admit(int length) {
    if (_closed) {
      throw const ZipWriteException('The ZIP entry is already closed.');
    }
    _entry.uncompressedSize += length;
    if (_entry.uncompressedSize > StreamingZipWriter.maxZip32) {
      throw const ZipWriteException('ZIP entry exceeds the size limit.');
    }
    final maxEntryUncompressedBytes = _writer._maxEntryUncompressedBytes;
    if (maxEntryUncompressedBytes != null &&
        _entry.uncompressedSize > maxEntryUncompressedBytes) {
      throw const ZipWriteException('ZIP entry exceeds the size limit.');
    }
    _writer._totalUncompressed += length;
    if (_writer._maxTotalUncompressedBytes != null &&
        _writer._totalUncompressed > _writer._maxTotalUncompressedBytes) {
      throw const ZipWriteException(
        'Export exceeds the total uncompressed size limit.',
      );
    }
  }

  void _writeCompressed(List<int> chunk) {
    _entry.compressedSize += chunk.length;
    if (_entry.compressedSize > StreamingZipWriter.maxZip32) {
      throw const ZipWriteException('ZIP entry exceeds the size limit.');
    }
    if (_writer._offset + chunk.length > _writer._archiveLimit) {
      throw const ZipWriteException(
        'Export exceeds the 4 GiB ZIP limit; use selected-section export.',
      );
    }
    _writer._writeBytes(chunk is Uint8List ? chunk : Uint8List.fromList(chunk));
  }
}
