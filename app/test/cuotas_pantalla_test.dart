import 'package:decimal/decimal.dart';
import 'package:facturador/core/modelos.dart';
import 'package:facturador/core/repositorio.dart';
import 'package:facturador/main.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

// Todo pasa por la pantalla real: se arma la venta tocando, se confirma, y se
// compara lo que se VE contra el JSON que recibió el repositorio.
void main() {
  late RepositorioMemoria repo;

  setUp(() {
    repo = RepositorioMemoria();
    router.go('/');
  });

  Future<void> agregar(
    WidgetTester tester, {
    String producto = 'Silicona transparente',
    required String precio,
  }) async {
    await tester.tap(find.widgetWithText(ListTile, producto).first);
    await tester.pumpAndSettle();
    await tester.enterText(
      find.widgetWithText(TextField, 'Precio unitario con IGV (S/)'),
      precio,
    );
    await tester.tap(find.text('Agregar ítem'));
    await tester.pumpAndSettle();
  }

  Future<void> abrir(
    WidgetTester tester, {
    required String precio,
    bool credito = true,
  }) async {
    // Pantalla alta: el ListView construye solo lo visible.
    tester.view.physicalSize = const Size(1000, 4000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [repositorioProvider.overrideWithValue(repo)],
        child: const FacturadorApp(),
      ),
    );
    router.go('/nueva-venta/boleta');
    await tester.pumpAndSettle();
    await tester.tap(find.text('María Quispe Rojas'));
    await agregar(tester, precio: precio);
    if (credito) {
      await tester.tap(find.text('Contado'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Crédito').last);
      await tester.pumpAndSettle();
    }
  }

  Future<void> ponerN(WidgetTester tester, String n) async {
    await tester.enterText(
      find.widgetWithText(TextField, 'Número de cuotas'),
      n,
    );
    await tester.pumpAndSettle();
  }

  Future<void> confirmar(WidgetTester tester) async {
    await tester.tap(find.text('Confirmar y guardar'));
    await tester.pumpAndSettle();
  }

  Finder filaCuota(int numero) =>
      find.widgetWithText(ListTile, 'Cuota $numero');

  /// Fecha y monto tal como se leen en la fila, en el formato del JSON.
  (String, String) visto(WidgetTester tester, int numero) {
    final textos = tester
        .widgetList<Text>(
          find.descendant(of: filaCuota(numero), matching: find.byType(Text)),
        )
        .map((texto) => texto.data ?? '')
        .toList();
    final fecha = textos
        .map(RegExp(r'(\d{2})/(\d{2})/(\d{4})').firstMatch)
        .nonNulls
        .firstOrNull;
    final monto = textos.firstWhere((texto) => texto.startsWith('S/ '));
    return (
      fecha == null ? 'sin fecha' : '${fecha[3]}-${fecha[2]}-${fecha[1]}',
      monto.substring(3),
    );
  }

  List<Map<String, dynamic>> enviadas() =>
      repo.ventasLocales.single.toJson()['cuotas']
          as List<Map<String, dynamic>>;

  Decimal sumar(Iterable<String> montos) =>
      montos.fold(Decimal.zero, (suma, m) => suma + Decimal.parse(m));

  void enviadoEsLoVisto(List<(String, String)> vistas) {
    expect([
      for (final c in enviadas()) (c['fecha_vencimiento'], c['monto']),
    ], vistas);
  }

  testWidgets('lo que se ve es lo que se envía y suma exactamente el total', (
    tester,
  ) async {
    await abrir(tester, precio: '211.00');
    final vistas = [for (var i = 1; i <= 3; i++) visto(tester, i)];
    expect(vistas.map((v) => v.$2), ['70.33', '70.33', '70.34']);
    expect(find.text('Suma de cuotas: S/ 211.00'), findsOneWidget);

    await confirmar(tester);

    enviadoEsLoVisto(vistas);
    expect(enviadas().map((c) => c['numero']), [1, 2, 3]);
    expect(
      sumar(enviadas().map((c) => c['monto'] as String)),
      Decimal.parse('211.00'),
    );
  });

  testWidgets('cambiar una fecha hace que se envíe la cambiada', (
    tester,
  ) async {
    await abrir(tester, precio: '211.00');
    final antes = [for (var i = 1; i <= 3; i++) visto(tester, i)];

    await tester.tap(filaCuota(2));
    await tester.pumpAndSettle();
    // El calendario abre en el mes de la cuota; se elige otro día de ese mes.
    final nuevoDia = antes[1].$1.endsWith('-15') ? '16' : '15';
    await tester.tap(find.text(nuevoDia));
    await tester.tap(find.text('Aceptar'));
    await tester.pumpAndSettle();

    final esperada = '${antes[1].$1.substring(0, 8)}$nuevoDia';
    final vistas = [for (var i = 1; i <= 3; i++) visto(tester, i)];
    expect(vistas, [antes[0], (esperada, '70.33'), antes[2]]);

    await confirmar(tester);
    enviadoEsLoVisto(vistas);
  });

  testWidgets('fechas desordenadas se avisan en la fila y no se envían', (
    tester,
  ) async {
    await abrir(tester, precio: '211.00');
    await tester.tap(filaCuota(1));
    await tester.pumpAndSettle();
    // Tres meses después de la cuota 1 siempre es posterior a la cuota 2.
    for (var i = 0; i < 3; i++) {
      await tester.tap(find.byIcon(Icons.chevron_right));
      await tester.pumpAndSettle();
    }
    await tester.tap(find.text('10'));
    await tester.tap(find.text('Aceptar'));
    await tester.pumpAndSettle();

    expect(
      find.descendant(
        of: filaCuota(2),
        matching: find.textContaining('Debe vencer después de la cuota 1'),
      ),
      findsOneWidget,
    );
    await confirmar(tester);
    expect(repo.ventasLocales, isEmpty);
  });

  for (final n in ['', '0', 'abc', '-3', '2.5', '121']) {
    testWidgets('N inválido "$n" se marca en el campo y no se envía', (
      tester,
    ) async {
      await abrir(tester, precio: '211.00');
      await ponerN(tester, n);

      expect(
        find.descendant(
          of: find.widgetWithText(TextField, 'Número de cuotas'),
          matching: find.text('Escribe un número entero de 1 a 120.'),
        ),
        findsOneWidget,
      );
      expect(find.textContaining('Suma de cuotas'), findsNothing);
      await confirmar(tester);
      expect(repo.ventasLocales, isEmpty);

      // Corregirlo desbloquea la venta.
      await ponerN(tester, '2');
      await confirmar(tester);
      expect(enviadas(), hasLength(2));
    });
  }

  testWidgets('un total que no alcanza para N cuotas no se envía', (
    tester,
  ) async {
    await abrir(tester, precio: '1.80');
    await ponerN(tester, '120');

    expect(
      find.descendant(
        of: find.widgetWithText(TextField, 'Número de cuotas'),
        matching: find.textContaining('no alcanza para 120 cuotas'),
      ),
      findsOneWidget,
    );
    await confirmar(tester);
    expect(repo.ventasLocales, isEmpty);
  });

  testWidgets('agregar un ítem recalcula los montos y conserva las fechas', (
    tester,
  ) async {
    await abrir(tester, precio: '211.00');
    await tester.tap(filaCuota(1));
    await tester.pumpAndSettle();
    final original = visto(tester, 1).$1;
    final nuevoDia = original.endsWith('-15') ? '16' : '15';
    await tester.tap(find.text(nuevoDia));
    await tester.tap(find.text('Aceptar'));
    await tester.pumpAndSettle();

    await agregar(tester, producto: 'Vidrio bronce 4 mm', precio: '89.02');

    final vistas = [for (var i = 1; i <= 3; i++) visto(tester, i)];
    expect(vistas.map((v) => v.$2), ['100.01', '100.01', '100.00']);
    expect(vistas.first.$1, '${original.substring(0, 8)}$nuevoDia');
    expect(find.text('Suma de cuotas: S/ 300.02'), findsOneWidget);
    await confirmar(tester);
    enviadoEsLoVisto(vistas);
    expect(
      sumar(enviadas().map((c) => c['monto'] as String)),
      Decimal.parse('300.02'),
    );
  });

  testWidgets('al contado no se mandan cuotas', (tester) async {
    await abrir(tester, precio: '211.00', credito: false);
    await confirmar(tester);
    expect(repo.ventasLocales.single.formaPago, FormaPago.CONTADO);
    expect(enviadas(), isEmpty);
  });
}
