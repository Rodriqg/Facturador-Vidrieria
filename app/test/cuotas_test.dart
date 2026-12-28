import 'package:decimal/decimal.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:facturador/core/calculos.dart';
import 'package:facturador/core/modelos.dart';

void main() {
  Decimal sumar(Iterable<Decimal> montos) =>
      montos.fold(Decimal.zero, (suma, monto) => suma + monto);

  test('reparte 211.00 en tres cuotas y la suma es exacta', () {
    final montos = repartirMontosCuotas(Decimal.parse('211.00'), 3);

    expect(montos, [
      Decimal.parse('70.33'),
      Decimal.parse('70.33'),
      Decimal.parse('70.34'),
    ]);
    expect(sumar(montos), Decimal.parse('211.00'));
  });

  test('reparte un monto divisible sin diferencia', () {
    final montos = repartirMontosCuotas(Decimal.parse('300.00'), 3);

    expect(montos, List.filled(3, Decimal.parse('100.00')));
    expect(sumar(montos), Decimal.parse('300.00'));
  });

  test('calcula otros montos y cantidades de cuotas', () {
    final cien = repartirMontosCuotas(Decimal.parse('100.00'), 3);
    final doscientosOnce = repartirMontosCuotas(Decimal.parse('211.00'), 4);

    expect(cien, [
      Decimal.parse('33.33'),
      Decimal.parse('33.33'),
      Decimal.parse('33.34'),
    ]);
    expect(sumar(cien), Decimal.parse('100.00'));
    expect(doscientosOnce.length, 4);
    expect(sumar(doscientosOnce), Decimal.parse('211.00'));
  });

  test('barrido: suma exacta, y si es válido todas las cuotas son positivas', () {
    final centimos = [
      for (var c = 1; c <= 300; c++) c,
      for (var c = 301; c <= 1000000; c += 7919) c,
      21100, 176000, 999999999,
    ];
    var validos = 0, invalidos = 0;
    for (final c in centimos) {
      final total = (Decimal.fromInt(c) * Decimal.parse('0.01'));
      for (var n = 1; n <= maximoCuotas; n++) {
        final montos = repartirMontosCuotas(total, n);
        final caso = '$total en $n';
        expect(montos, hasLength(n), reason: caso);
        expect(sumar(montos), total, reason: caso);
        expect(
          montos.every((m) => m == redondear2(m)),
          isTrue,
          reason: '$caso: más de dos decimales',
        );
        final positivas = montos.every((m) => m > Decimal.zero);
        expect(
          errorNumeroCuotas('$n', total) == null,
          positivas,
          reason: caso,
        );
        positivas ? validos++ : invalidos++;
      }
    }
    expect(validos, greaterThan(0));
    expect(invalidos, greaterThan(0));
  });

  test('rechaza repartos con cuotas en cero o negativas', () {
    for (final (total, n) in [('0.60', 120), ('1.80', 120), ('0.01', 3)]) {
      expect(
        errorNumeroCuotas('$n', Decimal.parse(total)),
        contains('no alcanza para $n cuotas'),
      );
    }
    expect(errorNumeroCuotas('1', Decimal.parse('0.01')), isNull);
    expect(errorNumeroCuotas('3', Decimal.parse('0.03')), isNull);
    expect(errorNumeroCuotas('120', Decimal.parse('211.00')), isNull);
    expect(errorNumeroCuotas('3', Decimal.zero), contains('Agrega ítems'));
  });

  test('sumarMeses respeta el fin de mes y el cambio de año', () {
    String iso(DateTime f) => f.toIso8601String();
    final enero = DateTime(2027, 1, 31, 23, 59);
    expect(iso(sumarMeses(enero, 1)), '2027-02-28T00:00:00.000');
    // Desde la fecha base, no encadenado: marzo recupera el 31.
    expect(iso(sumarMeses(enero, 2)), '2027-03-31T00:00:00.000');
    expect(iso(sumarMeses(enero, 13)), '2028-02-29T00:00:00.000');
    expect(
      iso(sumarMeses(DateTime(2026, 12, 28), 1)),
      '2027-01-28T00:00:00.000',
    );
  });

  test('las fechas propuestas siempre van en orden, sea cual sea el día', () {
    for (var d = 0; d < 1461; d++) {
      final hoy = DateTime(2027, 1, 1 + d, 23, 59);
      final fechas = [for (var i = 1; i <= 12; i++) sumarMeses(hoy, i)];
      for (var i = 0; i < fechas.length; i++) {
        expect(errorFechaCuota(fechas, i, hoy), isNull, reason: '$hoy, $i');
      }
    }
  });

  test('una cuota que vence hoy o el mismo día que la anterior es error', () {
    final hoy = DateTime(2027, 1, 15, 10);
    final repetida = DateTime(2027, 1, 16);
    expect(
      errorFechaCuota([DateTime(2027, 1, 15)], 0, hoy),
      'Debe vencer después de hoy.',
    );
    expect(errorFechaCuota([repetida, repetida], 0, hoy), isNull);
    expect(
      errorFechaCuota([repetida, repetida], 1, hoy),
      'Debe vencer después de la cuota 1.',
    );
  });

  test('la venta crédito serializa cuotas con montos exactos', () {
    final total = Decimal.parse('211.00');
    final montos = repartirMontosCuotas(total, 3);
    final venta = VentaNueva(
      id: 'venta-1',
      tipo: TipoVenta.BOLETA,
      clienteId: 'cliente-1',
      formaPago: FormaPago.CREDITO,
      items: const [],
      cuotas: [
        for (var i = 0; i < montos.length; i++)
          Cuota(
            numero: i + 1,
            monto: montos[i],
            fechaVencimiento: DateTime(2027, i + 1, 15),
          ),
      ],
    );

    final cuotas = venta.toJson()['cuotas'] as List<Map<String, dynamic>>;
    expect(cuotas, hasLength(3));
    expect(cuotas.first, {
      'numero': 1,
      'monto': '70.33',
      'fecha_vencimiento': '2027-01-15',
    });
    expect(
      sumar(cuotas.map((cuota) => Decimal.parse(cuota['monto'] as String))),
      total,
    );
  });
}
