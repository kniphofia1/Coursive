import 'dart:collection';
import 'dart:math' as math;
import 'dart:ui';

/// Keep the paint order in the document. The grid stores handles, so splitting
/// a stroke only moves the subsequent page offsets, never their grid entries.
final class _Page {
  _Page(this.start);
  int start, count = 0;
}

final class _Slot<T> {
  _Slot(this.value, this.page, this.offset);
  final T value;
  _Page page;
  int offset;
  int get index => page.start + offset;
  Rect? bounds;
}

/// An ordered, mutable document collection with unique IDs. There is one slot
/// per object, in at most 128 cells or one overflow set. Structural edits
/// update both indexes. Call refresh when an existing object's bounds change.
class SpatialList<T> extends ListBase<T> {
  SpatialList(this.idOf, this.boundsOf, {this.cellSize = 512});
  final String Function(T) idOf;
  final Rect? Function(T) boundsOf;
  final int cellSize;
  static const _capacity = 64;
  final _items = <_Slot<T>>[];
  final _byId = <String, _Slot<T>>{};
  final _cells = <(int, int), Set<_Slot<T>>>{};
  final _large = <_Slot<T>>{};
  void Function(String)? boundsChanged;
  T? byId(String id) => _byId[id]?.value;
  int indexOfId(String id) => _byId[id]?.index ?? -1;

  void attached(T value) {}
  void detached(T value) {}

  // Oversized objects are indexed once. Huge viewports inspect occupied
  // buckets instead of enumerating millions of empty coordinates.
  void _visit(
    Rect area,
    int limit,
    void Function((int, int)) visit,
    VoidCallback overflow,
  ) {
    if (!area.isFinite) {
      overflow();
      return;
    }
    final l = (area.left / cellSize).floor(),
        r = (area.right / cellSize).floor();
    final t = (area.top / cellSize).floor(),
        b = (area.bottom / cellSize).floor();
    if (r - l > limit || b - t > limit || (r - l + 1) * (b - t + 1) > limit) {
      overflow();
      return;
    }
    for (var x = l; x <= r; x++) {
      for (var y = t; y <= b; y++) {
        visit((x, y));
      }
    }
  }

  void _update(_Slot<T> slot, Rect? next) {
    final old = slot.bounds;
    if (old == next) return;
    // Small drags often stay in the same set of cells. The precise hit
    // bounds and dependent edges must still see every movement.
    if (old != null && next != null && old.isFinite && next.isFinite &&
        (old.left / cellSize).floor() == (next.left / cellSize).floor() &&
        (old.right / cellSize).floor() == (next.right / cellSize).floor() &&
        (old.top / cellSize).floor() == (next.top / cellSize).floor() &&
        (old.bottom / cellSize).floor() == (next.bottom / cellSize).floor()) {
      slot.bounds = next;
      boundsChanged?.call(idOf(slot.value));
      return;
    }
    if (old != null) {
      _visit(old, 128, (cell) {
        final bucket = _cells[cell]!..remove(slot);
        if (bucket.isEmpty) _cells.remove(cell);
      }, () => _large.remove(slot));
    }
    slot.bounds = next;
    if (next != null) {
      _visit(next, 128, (cell) {
        (_cells[cell] ??= {}).add(slot);
      }, () => _large.add(slot));
    }
    boundsChanged?.call(idOf(slot.value));
  }

  void refresh(String id) {
    final slot = _byId[id];
    if (slot != null) _update(slot, boundsOf(slot.value));
  }

  List<int> intersecting(Rect area, {Iterable<String> include = const []}) {
    // A slot may occur in many cells. Group by 32 consecutive document
    // positions so a dense view sorts groups, not every visible stroke.
    // These masks belong only to this query, even across insertion or undo.
    final masks = <int, int>{};
    void add(_Slot<T> entry) {
      final index = entry.index, group = index >> 5;
      masks[group] = (masks[group] ?? 0) | (1 << (index & 31));
    }

    void collect(Iterable<_Slot<T>> entries) {
      for (final entry in entries) {
        if (entry.bounds!.overlaps(area)) add(entry);
      }
    }

    collect(_large);
    _visit(
      area,
      math.max(16, _cells.length * 2),
      (cell) {
        final bucket = _cells[cell];
        if (bucket != null) collect(bucket);
      },
      () {
        // A sparse, zoomed-out view spans many empty cells. Reject remote
        // buckets before looking at the objects they contain.
        _cells.forEach((cell, bucket) {
          final (x, y) = cell;
          if (x * cellSize >= area.right ||
              (x + 1) * cellSize <= area.left ||
              y * cellSize >= area.bottom ||
              (y + 1) * cellSize <= area.top) {
            return;
          }
          collect(bucket);
        });
      },
    );
    for (final id in include) {
      final entry = _byId[id];
      if (entry != null) add(entry);
    }
    final indices = <int>[];
    final groups = masks.keys.toList()..sort();
    for (final group in groups) {
      var bits = masks[group]!;
      while (bits != 0) {
        // Extract and clear the lowest set bit, preserving paint order.
        final offset = (bits & -bits).bitLength - 1;
        indices.add((group << 5) + offset);
        bits &= bits - 1;
      }
    }
    return indices;
  }

  Iterable<T> within(Rect area, {Iterable<String> include = const []}) =>
      intersecting(area, include: include).map((i) => this[i]);

  Iterable<T> ordered(Iterable<String> ids) {
    final indices = ids.map(indexOfId).where((i) => i >= 0).toList()..sort();
    return indices.map((i) => this[i]);
  }

  void _attach(_Slot<T> slot) {
    final item = slot.value;
    _byId[idOf(item)] = slot;
    attached(item);
    _update(slot, boundsOf(item));
  }

  void _detach(_Slot<T> slot) {
    final item = slot.value;
    if (identical(_byId[idOf(item)], slot)) _byId.remove(idOf(item));
    detached(item);
    _update(slot, null);
  }

  @override
  int get length => _items.length;
  @override
  set length(int value) {
    RangeError.checkValueInInterval(value, 0, length);
    removeRange(value, length);
  }

  @override
  T operator [](int index) => _items[index].value;
  @override
  void operator []=(int index, T value) {
    final old = _items[index];
    if (identical(old.value, value)) return;
    _detach(old);
    _attach(_items[index] = _Slot(value, old.page, old.offset));
  }

  @override
  void add(T element) {
    final page = isEmpty || _items.last.page.count >= _capacity
        ? _Page(length)
        : _items.last.page;
    final slot = _Slot(element, page, page.count++);
    _items.add(slot);
    _attach(slot);
  }

  @override
  void addAll(Iterable<T> iterable) {
    for (final v in identical(iterable, this) ? toList() : iterable) {
      add(v);
    }
  }

  @override
  void insert(int index, T element) => replaceRange(index, index, [element]);
  @override
  void insertAll(int index, Iterable<T> iterable) =>
      replaceRange(index, index, iterable);
  @override
  T removeAt(int index) {
    final old = this[index];
    removeRange(index, index + 1);
    return old;
  }

  @override
  void removeWhere(bool Function(T) test) => _filter(test);
  @override
  void retainWhere(bool Function(T) test) => _filter((item) => !test(item));
  void _filter(bool Function(T) drop) {
    final keep = <_Slot<T>>[];
    for (final entry in _items) {
      if (drop(entry.value)) {
        _detach(entry);
      } else {
        keep.add(entry);
      }
    }
    if (keep.length == length) return;
    _items
      ..clear()
      ..addAll(keep);
    _repage(0, length);
  }

  void _repage(int start, int end) {
    for (var i = start; i < end;) {
      final page = _Page(i);
      while (i < end && page.count < _capacity) {
        _items[i++]
          ..page = page
          ..offset = page.count++;
      }
    }
    for (var i = end; i < length;) {
      final page = _items[i].page;
      page.start = i;
      i += page.count;
    }
  }

  @override
  void removeRange(int start, int end) => replaceRange(start, end, <T>[]);
  @override
  void replaceRange(int start, int end, Iterable<T> newContents) {
    RangeError.checkValidRange(start, end, length);
    if (start == length) return addAll(newContents);
    final first = _items[start].page.start;
    final last = _items[math.max(start, end - 1)].page;
    final after = last.start + last.count;
    final entries = [for (final value in newContents) _Slot(value, last, 0)];
    for (var i = start; i < end; i++) {
      _detach(_items[i]);
    }
    _items.replaceRange(start, end, entries);
    _repage(first, after + entries.length - (end - start));
    for (final slot in entries) {
      _attach(slot);
    }
  }

  // ListBase writes through []= one slot at a time. During a permutation
  // that temporarily duplicates IDs and detaches still-live secondary keys.
  @override
  void setRange(int start, int end, Iterable<T> iterable, [int skipCount = 0]) {
    RangeError.checkValidRange(start, end, length);
    RangeError.checkNotNegative(skipCount);
    final count = end - start;
    final replacement = iterable.skip(skipCount).take(count).toList();
    if (replacement.length != count) throw StateError('Too few elements');
    replaceRange(start, end, replacement);
  }

  @override
  void setAll(int index, Iterable<T> iterable) {
    final replacement = iterable.toList();
    replaceRange(index, index + replacement.length, replacement);
  }

  @override
  void sort([int Function(T, T)? compare]) {
    final sorted = toList()..sort(compare);
    replaceRange(0, length, sorted);
  }

  @override
  void shuffle([math.Random? random]) {
    final shuffled = toList()..shuffle(random);
    replaceRange(0, length, shuffled);
  }
}
