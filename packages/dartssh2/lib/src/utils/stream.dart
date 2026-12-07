import 'dart:async';
import 'dart:math';

import 'dart:typed_data';

import 'package:meta/meta.dart';

class MaxChunkSize extends StreamTransformerBase<Uint8List, Uint8List> {
  MaxChunkSize(this.size);

  final int size;

  @override
  Stream<Uint8List> bind(Stream<Uint8List> stream) async* {
    await for (var chunk in stream) {
      if (chunk.length < size) {
        yield chunk;
        continue;
      }

      final blocks = chunk.length ~/ size;

      for (var i = 0; i < blocks; i++) {
        yield Uint8List.sublistView(chunk, i * size, (i + 1) * size);
      }

      if (blocks * size < chunk.length) {
        yield Uint8List.sublistView(chunk, blocks * size);
      }
    }
  }
}

/// A helper class that can be used to read data from a data stream on demand.
abstract class StreamConsumerBase<T> {
  /// Creates a new [StreamConsumer] that reads from [stream].
  ///
  /// The underlying [stream] is paused during calls to [read].
  StreamConsumerBase(Stream<T> stream) : _stream = StreamIterator(stream);

  /// The underlying stream being read from.
  final StreamIterator<T> _stream;

  /// The current chunk being read from. `null` when the next chunk needs to be
  /// read from the stream.
  T? _currentChunk;

  /// The amount of bytes that have been read from [_currentChunk].
  var _currentOffset = 0;

  /// Returns the length of type [T].
  @protected
  int getLength(T chunk);

  /// Returns a sublist view of type [T] from [start] to [end].
  @protected
  T getSublistView(T chunk, int start, int end);

  /// Whether a buffered chunk is already available to read synchronously
  /// without awaiting the underlying stream.
  bool get hasBufferedData => _currentChunk != null;

  /// Synchronously reads up to [size] bytes from the already-buffered
  /// [_currentChunk], or returns `null` if no chunk is currently buffered.
  T? readBufferedSync(int size) {
    final chunk = _currentChunk;
    if (chunk == null) return null;
    return _takeFromCurrent(chunk, size);
  }

  /// Reads up to [size] bytes from the stream.
  ///
  /// The returned data may be less than [size] if the end of the stream is
  /// reached or if chunk boundaries are encountered.
  ///
  /// Returns `null` if the end of the stream is reached.
  Future<T?> read(int size) async {
    final buffered = _currentChunk;
    if (buffered != null) {
      return _takeFromCurrent(buffered, size);
    }

    if (!await _stream.moveNext()) {
      return null;
    }

    final chunk = _stream.current;
    _currentChunk = chunk;
    _currentOffset = 0;
    return _takeFromCurrent(chunk, size);
  }

  T _takeFromCurrent(T chunk, int size) {
    final chunkLength = getLength(chunk);

    // Fast path when the entire buffered chunk can be returned directly
    // without allocating a sublist view.
    if (_currentOffset == 0 && size >= chunkLength) {
      _currentChunk = null;
      return chunk;
    }

    final effectSize = min(
      size,
      chunkLength - _currentOffset,
    );

    final result = getSublistView(
      chunk,
      _currentOffset,
      _currentOffset + effectSize,
    );

    _currentOffset += effectSize;

    if (_currentOffset >= chunkLength) {
      _currentChunk = null;
    }

    return result;
  }

  /// Dispose the consumer and cancel the underlying stream.
  Future<void> cancel() async {
    _currentChunk = null;
    _currentOffset = 0;
    await _stream.cancel();
  }
}

/// A helper class that can be used to read data from a byte stream on demand.
class StreamConsumer extends StreamConsumerBase<Uint8List> {
  StreamConsumer(super.stream);

  @override
  int getLength(Uint8List chunk) {
    return chunk.length;
  }

  @override
  Uint8List getSublistView(Uint8List chunk, int start, int end) {
    return Uint8List.sublistView(chunk, start, end);
  }
}
