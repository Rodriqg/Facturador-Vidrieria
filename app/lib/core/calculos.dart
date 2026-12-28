import 'package:decimal/decimal.dart';

Decimal round4(Decimal anchoCm, Decimal altoCm) =>
    (anchoCm * altoCm / Decimal.fromInt(900))
        .toDecimal(scaleOnInfinitePrecision: 10)
        .round(scale: 4);

Decimal precioSugeridoPie2({
  required Decimal anchoCm,
  required Decimal altoCm,
  required Decimal precioPie2,
  required Decimal redondeoPaso,
  required bool clienteFrecuente,
}) {
  final pie2 = round4(anchoCm, altoCm);
  final bruto = pie2 * precioPie2;
  final unidades = (bruto / redondeoPaso)
      .toDecimal(scaleOnInfinitePrecision: 10);
  final ajustado = clienteFrecuente
      ? unidades.floor(scale: 0)
      : unidades.ceil(scale: 0);
  return ajustado * redondeoPaso;
}

class TotalesVenta {
  const TotalesVenta({
    required this.opGravada,
    required this.igv,
    required this.total,
  });
  final Decimal opGravada, igv, total;
}

Decimal redondear2(Decimal valor) => valor.round(scale: 2);

/// Reparte el total en cuotas de dos decimales; el resto exacto va a la última.
/// Un N menor que 1 se trata como 1 para evitar una lista vacía.
List<Decimal> repartirMontosCuotas(Decimal total, int n) {
  final cantidad = n < 1 ? 1 : n;
  final montoBase = redondear2(
    (total / Decimal.fromInt(cantidad))
        .toDecimal(scaleOnInfinitePrecision: 10),
  );
  final cuotas = List<Decimal>.filled(cantidad, montoBase);
  var sumaAnteriores = Decimal.zero;
  for (var i = 0; i < cantidad - 1; i++) {
    sumaAnteriores += cuotas[i];
  }
  cuotas[cantidad - 1] = total - sumaAnteriores;
  return cuotas;
}

const maximoCuotas = 120;

/// Por qué no se puede repartir [total] en las cuotas que dice [texto], o
/// `null` si se puede. El mensaje va junto al campo: nunca se corrige el número
/// en silencio.
String? errorNumeroCuotas(String texto, Decimal total) {
  final n = RegExp(r'^\d+$').hasMatch(texto.trim())
      ? int.tryParse(texto.trim())
      : null;
  if (n == null || n < 1 || n > maximoCuotas) {
    return 'Escribe un número entero de 1 a $maximoCuotas.';
  }
  if (total <= Decimal.zero) {
    return 'Agrega ítems con importe para calcular las cuotas.';
  }
  // Con un total chico, el redondeo deja cuotas en cero o la última negativa.
  if (repartirMontosCuotas(total, n).any((monto) => monto <= Decimal.zero)) {
    return 'S/ ${total.toStringAsFixed(2)} no alcanza para $n cuotas. '
        'Usa menos cuotas.';
  }
  return null;
}

/// Mismo día [meses] después; si ese mes no lo tiene, su último día
/// (31 ene → 28 o 29 feb). Devuelve la medianoche local, sin hora.
DateTime sumarMeses(DateTime fecha, int meses) {
  final ultimoDia = DateTime(fecha.year, fecha.month + meses + 1, 0).day;
  return DateTime(
    fecha.year,
    fecha.month + meses,
    fecha.day > ultimoDia ? ultimoDia : fecha.day,
  );
}

/// Cada cuota vence después de la anterior, y la primera después de [hoy].
String? errorFechaCuota(List<DateTime> fechas, int indice, DateTime hoy) {
  if (indice > 0) {
    return fechas[indice].isAfter(fechas[indice - 1])
        ? null
        : 'Debe vencer después de la cuota $indice.';
  }
  return fechas.first.isAfter(DateTime(hoy.year, hoy.month, hoy.day))
      ? null
      : 'Debe vencer después de hoy.';
}

TotalesVenta calcularTotales({
  required Iterable<Decimal> importesConIgv,
}) {
  final igvPorcentaje = Decimal.parse('0.18');
  var opGravada = Decimal.zero;
  var igv = Decimal.zero;
  var total = Decimal.zero;
  for (final importe in importesConIgv) {
    final valorVenta = redondear2(
      (importe / (Decimal.one + igvPorcentaje))
          .toDecimal(scaleOnInfinitePrecision: 10),
    );
    final igvItem = redondear2(importe - valorVenta);
    opGravada += valorVenta;
    igv += igvItem;
    total += redondear2(importe);
  }
  return TotalesVenta(
    opGravada: redondear2(opGravada),
    igv: redondear2(igv),
    total: redondear2(total),
  );
}
