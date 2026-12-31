import 'dart:convert';
import 'dart:typed_data';

import 'package:gtfs_realtime_bindings/gtfs_realtime_bindings.dart';

import '../config.dart';
import '../net/gtt_http.dart';

/// Un singolo passaggio di un mezzo alla fermata.
class PassaggioArrivo {
  const PassaggioArrivo({
    required this.orario,
    required this.isRealtime,
  });

  /// Orario in formato "HH:mm" (es. "19:40").
  final String orario;

  /// Vero se il passaggio è stimato in tempo reale via GPS/telemetria GTT;
  /// falso se si tratta dell'orario pianificato da orario statico.
  final bool isRealtime;

  DateTime? parseData(DateTime oraRif) {
    final parti = orario.split(':');
    if (parti.length < 2) return null;
    final hStr = RegExp(r'^\d+').stringMatch(parti[0].trim());
    final mStr = RegExp(r'^\d+').stringMatch(parti[1].trim());
    final h = hStr == null ? null : int.tryParse(hStr);
    final m = mStr == null ? null : int.tryParse(mStr);
    if (h == null || m == null) return null;

    var arrivo = DateTime(oraRif.year, oraRif.month, oraRif.day, h % 24, m);
    if (h >= 24) {
      arrivo = arrivo.add(Duration(days: h ~/ 24));
    } else if (arrivo.isBefore(oraRif.subtract(const Duration(hours: 2)))) {
      arrivo = arrivo.add(const Duration(days: 1));
    } else if (arrivo.isAfter(oraRif.add(const Duration(hours: 12)))) {
      arrivo = arrivo.subtract(const Duration(days: 1));
    }
    return arrivo;
  }

  /// Minuti mancanti rispetto a [oraRif].
  ///
  /// Restituisce la differenza in minuti:
  /// - <= 0: "in arrivo" / adesso
  /// - > 0: minuti attesi
  /// - null: se l'orario non è valido
  int? minutiMancanti(DateTime oraRif) {
    final arrivo = parseData(oraRif);
    if (arrivo == null) return null;
    return arrivo.difference(oraRif).inMinutes;
  }

  /// Descrizione breve dell'arrivo rispetto ad adesso.
  String etichettaTempo(DateTime oraRif) {
    final min = minutiMancanti(oraRif);
    if (min == null) return orario;
    if (min <= 0) return 'Adesso';
    if (min == 1) return '1 min';
    if (min <= 45) return '$min min';
    return orario;
  }

  @override
  String toString() => '$orario (${isRealtime ? "in tempo reale" : "programmato"})';
}

/// Tutti i passaggi previsti per una linea a una fermata.
class ArriviLinea {
  const ArriviLinea({
    required this.linea,
    this.lineaAlias,
    required this.direzione,
    this.direzioneBreve,
    this.avviso = false,
    required this.passaggi,
  });

  /// Nome visualizzato della linea (es. "64", "10N", "STAR 1").
  final String linea;
  final String? lineaAlias;

  /// Capolinea o direzione di marcia estesa.
  final String direzione;

  /// Direzione breve (es. "NAPOLI CAP").
  final String? direzioneBreve;

  /// Vero se GTT segnala un avviso attivo su questa linea.
  final bool avviso;

  /// Passaggi ordinati per orario.
  final List<PassaggioArrivo> passaggi;

  /// Il prossimo passaggio in assoluto, se presente.
  PassaggioArrivo? get prossimoPassaggio =>
      passaggi.isNotEmpty ? passaggi.first : null;

  @override
  String toString() => '$linea verso $direzione (${passaggi.length} passaggi)';
}

/// L'insieme di tutti i passaggi alle banchine di una fermata (palina).
class ArriviFermata {
  const ArriviFermata({
    required this.stopCode,
    this.stopId,
    required this.linee,
    required this.lettoIl,
  });

  /// Numero di palina (es. "40").
  final String stopCode;

  /// Id GTFS, se noto.
  final String? stopId;

  /// Le linee che transitano a questa palina con i loro passaggi.
  final List<ArriviLinea> linee;

  /// Quando è stata effettuata la lettura.
  final DateTime lettoIl;

  bool get isEmpty => linee.isEmpty;
  bool get isNotEmpty => linee.isNotEmpty;
}

/// Lettura degli arrivi in tempo reale e programmati per le fermate GTT.
class TripUpdatesGttSource {
  TripUpdatesGttSource({GttHttp? http}) : _http = http ?? GttHttp();

  final GttHttp _http;

  /// Scarica i transiti dal vivo per il numero di palina [palinaCode].
  Future<ArriviFermata> fetchArriviPalina(
    String palinaCode, {
    String? stopId,
  }) async {
    final cleanCode = palinaCode.trim();
    final sep = GttConfig.transitiPalinaUrl.contains('?') ? '&' : '?';
    final url =
        '${GttConfig.transitiPalinaUrl}${sep}palina=${Uri.encodeComponent(cleanCode)}&bacino=U&realtime=true&get_param=value';
    final jsonText = await _http.getText(url, timeout: const Duration(seconds: 10));
    return parseJsonTransiti(
      jsonText,
      stopCode: cleanCode,
      stopId: stopId,
      now: DateTime.now(),
    );
  }

  /// Parsa la risposta JSON dell'endpoint GTT CMS `palina.getTransitiOld`.
  ArriviFermata parseJsonTransiti(
    String jsonText, {
    required String stopCode,
    String? stopId,
    DateTime? now,
  }) {
    final lettoIl = now ?? DateTime.now();
    final pulito = jsonText.trim();
    if (pulito.isEmpty || pulito == 'null') {
      return ArriviFermata(
        stopCode: stopCode,
        stopId: stopId,
        linee: const [],
        lettoIl: lettoIl,
      );
    }

    final dynamic parsed;
    try {
      parsed = jsonDecode(pulito);
    } catch (_) {
      return ArriviFermata(
        stopCode: stopCode,
        stopId: stopId,
        linee: const [],
        lettoIl: lettoIl,
      );
    }

    if (parsed is! List) {
      return ArriviFermata(
        stopCode: stopCode,
        stopId: stopId,
        linee: const [],
        lettoIl: lettoIl,
      );
    }

    final linee = <ArriviLinea>[];
    for (final item in parsed) {
      if (item is! Map) continue;

      final linea = (item['Linea'] as String?)?.trim() ?? '';
      if (linea.isEmpty) continue;

      final lineaAlias = (item['LineaAlias'] as String?)?.trim();
      final direzione = (item['Direzione'] as String?)?.trim() ?? '';
      final direzioneBreve = (item['DirezioneBreve'] as String?)?.trim();
      final avviso = item['Avviso'] == true;

      // Realtime arrivals (PassaggiRT)
      final rtList = <String>[];
      final rawRt = item['PassaggiRT'];
      if (rawRt is List) {
        for (final r in rawRt) {
          if (r is String && r.trim().isNotEmpty) {
            rtList.add(r.trim());
          }
        }
      }

      // Planned arrivals (PassaggiPR or Passaggi)
      final prList = <String>[];
      final rawPr = item['PassaggiPR'];
      if (rawPr is List) {
        for (final p in rawPr) {
          if (p is String && p.trim().isNotEmpty) {
            prList.add(p.trim());
          }
        }
      } else if (item['Passaggi'] is String) {
        final rawString = item['Passaggi'] as String;
        for (final p in rawString.split(';')) {
          final trimmed = p.trim();
          if (trimmed.isNotEmpty) {
            prList.add(trimmed);
          }
        }
      }

      // Unione e deduplicazione 1-a-1 greedy tra PassaggiRT e PassaggiPR:
      // se `now` è passato esplicitamente, scarta anche i PR già trascorsi (>30s) e gli RT >60s nel passato.
      final filterPast = now != null;
      final rtCutoff = lettoIl.subtract(const Duration(seconds: 60));
      final prCutoff = lettoIl.subtract(const Duration(seconds: 30));

      final seenRt = <String>{};
      final keptRt = <({String orario, DateTime? date})>[];
      for (final rt in rtList) {
        if (!seenRt.add(rt)) continue;
        final d = PassaggioArrivo(orario: rt, isRealtime: true).parseData(lettoIl);
        if (filterPast && d != null && d.isBefore(rtCutoff)) continue;
        keptRt.add((orario: rt, date: d));
      }

      final seenPr = <String>{};
      final keptPr = <({String orario, DateTime? date})>[];
      for (final pr in prList) {
        if (!seenPr.add(pr)) continue;
        final d = PassaggioArrivo(orario: pr, isRealtime: false).parseData(lettoIl);
        if (filterPast && d != null && d.isBefore(prCutoff)) continue;
        keptPr.add((orario: pr, date: d));
      }

      final sortedPrDates = [
        for (final p in keptPr)
          if (p.date != null) p.date!,
      ]..sort();
      double? minGapMin;
      for (var i = 1; i < sortedPrDates.length; i++) {
        final gap = sortedPrDates[i].difference(sortedPrDates[i - 1]).inSeconds / 60.0;
        if (gap >= 2.0) {
          minGapMin = minGapMin == null ? gap : (gap < minGapMin ? gap : minGapMin);
        }
      }
      final toleranceSec = ((minGapMin == null
              ? 10.0
              : (minGapMin * 0.6).clamp(4.0, 12.0)) *
          60.0)
          .round();

      final pairs = <({int rtIdx, int prIdx, int deltaSec})>[];
      for (var r = 0; r < keptRt.length; r++) {
        for (var p = 0; p < keptPr.length; p++) {
          if (keptRt[r].orario == keptPr[p].orario) {
            pairs.add((rtIdx: r, prIdx: p, deltaSec: 0));
          } else if (keptRt[r].date != null && keptPr[p].date != null) {
            final delta = keptRt[r].date!.difference(keptPr[p].date!).inSeconds.abs();
            if (delta <= toleranceSec) {
              pairs.add((rtIdx: r, prIdx: p, deltaSec: delta));
            }
          }
        }
      }
      pairs.sort((a, b) => a.deltaSec.compareTo(b.deltaSec));

      final matchedRt = <int>{};
      final consumedPr = <int>{};
      for (final pair in pairs) {
        if (!matchedRt.contains(pair.rtIdx) && !consumedPr.contains(pair.prIdx)) {
          matchedRt.add(pair.rtIdx);
          consumedPr.add(pair.prIdx);
        }
      }

      final passaggi = <PassaggioArrivo>[];
      for (final rt in keptRt) {
        passaggi.add(PassaggioArrivo(orario: rt.orario, isRealtime: true));
      }
      for (var p = 0; p < keptPr.length; p++) {
        if (!consumedPr.contains(p)) {
          passaggi.add(PassaggioArrivo(orario: keptPr[p].orario, isRealtime: false));
        }
      }

      // Ordina i passaggi per data effettiva crescente
      passaggi.sort((a, b) {
        final da = a.parseData(lettoIl);
        final db = b.parseData(lettoIl);
        if (da != null && db != null && da != db) {
          return da.compareTo(db);
        }
        if (a.isRealtime != b.isRealtime) return a.isRealtime ? -1 : 1;
        return a.orario.compareTo(b.orario);
      });

      linee.add(ArriviLinea(
        linea: linea,
        lineaAlias: lineaAlias,
        direzione: direzione,
        direzioneBreve: direzioneBreve,
        avviso: avviso,
        passaggi: passaggi,
      ));
    }

    return ArriviFermata(
      stopCode: stopCode,
      stopId: stopId,
      linee: linee,
      lettoIl: lettoIl,
    );
  }

  /// Parsa il feed binario protobuf GTFS-Realtime `trip_update.aspx`.
  FeedMessage parseTripUpdatesProtobuf(Uint8List bytes) {
    return FeedMessage.fromBuffer(bytes);
  }
}
