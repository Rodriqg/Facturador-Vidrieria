import 'dart:async';
import 'dart:convert';

import 'package:decimal/decimal.dart';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:facturador/core/db/base_datos.dart';
import 'package:facturador/core/modelos.dart';
import 'package:facturador/core/repositorio.dart';
import 'package:facturador/core/repositorio_http.dart';
import 'package:facturador/main.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'repositorio_http_test.dart'
    show AdaptadorHttpFalso, TokenMemoria, jsonResponse;

/// Responde como el backend: los errores van en `application/problem+json`.
ResponseBody problema(int estado, String detalle) => ResponseBody.fromString(
  jsonEncode({'title': 'Error', 'status': estado, 'detail': detalle}),
  estado,
  headers: {
    Headers.contentTypeHeader: ['application/problem+json'],
  },
);

final _fecha = DateTime.utc(2026, 12, 27);

Cliente _cliente(String id, String nombre) => Cliente(
  id: id,
  tipoDocumento: TipoDocumento.DNI,
  numeroDocumento: '12345678',
  nombre: nombre,
  creadoEn: _fecha,
  actualizadoEn: _fecha,
);

VentaNueva _venta(String id, String clienteId, String item, String precio) =>
    VentaNueva(
      id: id,
      tipo: TipoVenta.BOLETA,
      clienteId: clienteId,
      formaPago: FormaPago.CONTADO,
      items: [
        VentaItemNueva(
          descripcion: item,
          cantidad: Decimal.parse('2'),
          modoPrecio: ModoPrecio.UNITARIO,
          precioUnitarioConIgv: Decimal.parse(precio),
        ),
      ],
    );

/// Servidor falso: `errores` decide por venta; lo que no está ahí se numera.
class Servidor {
  final errores = <String, ResponseBody Function()>{};

  /// Se consulta para las ventas cuyo id no se conoce de antemano (las que crea
  /// la pantalla).
  ResponseBody Function()? errorPorDefecto;
  final enviadas = <String>[];
  final registradas = <String, Map<String, dynamic>>{};
  bool sinRed = false;

  Future<ResponseBody> responder(RequestOptions pedido) async {
    if (sinRed) {
      throw DioException.connectionError(requestOptions: pedido, reason: 'x');
    }
    if (pedido.path == 'ventas' && pedido.method == 'POST') {
      final id = (pedido.data as Map)['id'] as String;
      enviadas.add(id);
      final error = errores[id] ?? errorPorDefecto;
      if (error != null) return error();
      registradas[id] = {
        'id': id,
        'tipo': 'BOLETA',
        'estado': 'NUMERADA',
        'serie': 'B001',
        'correlativo': registradas.length + 1,
        'total': '24.00',
      };
      return jsonResponse(registradas[id]!, status: 201);
    }
    if (pedido.path == 'ventas') {
      return jsonResponse({
        'items': registradas.values.toList(),
        'total': registradas.length,
      });
    }
    if (pedido.path.startsWith('ventas/')) {
      final venta = registradas[pedido.path.split('/').last];
      return venta == null ? problema(404, 'No existe') : jsonResponse(venta);
    }
    return jsonResponse({}, status: 201);
  }
}

void main() {
  late Servidor servidor;
  late AppDatabase db;
  late TokenMemoria token;
  late RepositorioHttp repo;

  Future<void> preparar() async {
    servidor = Servidor();
    db = AppDatabase(NativeDatabase.memory());
    token = TokenMemoria()..valor = 'jwt';
    repo = RepositorioHttp(
      db: db,
      dio: Dio(BaseOptions(baseUrl: 'https://api.example.test/api/v1'))
        ..httpClientAdapter = AdaptadorHttpFalso(servidor.responder),
      almacenToken: token,
    );
    await repo.guardarCliente(_cliente('c-vieja', 'Rosa Medina'));
    await repo.guardarCliente(_cliente('c-nueva', 'Pedro Salas'));
    await repo.guardarProducto(
      Producto(
        id: 'p-1',
        nombre: 'Silicona transparente',
        tipoPrecio: TipoPrecio.POR_UNIDAD,
        precioConIgv: Decimal.parse('12.00'),
        creadoEn: _fecha,
        actualizadoEn: _fecha,
      ),
    );
  }

  Future<void> encolarSinRed(VentaNueva venta) async {
    servidor.sinRed = true;
    await repo.guardarVentaOffline(venta);
    servidor.sinRed = false;
  }

  Future<Map<String, String>> estados() async => {
    for (final fila in await db.leerVentas()) fila.id: fila.estado,
  };

  group('cola', () {
    setUp(preparar);
    tearDown(() async {
      await repo.dispose();
      await db.close();
    });

    test('una rechazada en el medio no frena a las que siguen', () async {
      for (final id in ['a', 'b', 'c']) {
        await encolarSinRed(_venta(id, 'c-vieja', 'Vidrio', '10'));
      }
      servidor.errores['b'] = () => problema(422, 'No va');

      await repo.intentarSincronizar();

      expect(await estados(), {
        'a': 'SINCRONIZADA',
        'b': 'RECHAZADA',
        'c': 'SINCRONIZADA',
      });
    });

    test('la venta nueva se numera aunque la vieja sea rechazada', () async {
      await encolarSinRed(_venta('vieja', 'c-vieja', 'Espejo', '45.50'));
      servidor.errores['vieja'] = () => problema(422, 'Cliente dado de baja');

      final comprobante = await repo.guardarVentaOffline(
        _venta('nueva', 'c-nueva', 'Vidrio', '12'),
      );

      expect(comprobante?.serie, 'B001');
      final avisos = await repo.observarVentasNoRegistradas().first;
      expect(avisos.single.id, 'vieja');
      expect(avisos.single.cliente, 'Rosa Medina');
      expect(avisos.single.total, Decimal.parse('91.00'));
      expect(avisos.single.items, ['Espejo']);
      expect(avisos.single.motivo, 'Cliente dado de baja');
    });

    for (final codigo in [408, 429]) {
      test('un $codigo es pasajero: la venta se reintenta', () async {
        servidor.errores['v'] = () => problema(codigo, 'Después');
        await repo.guardarVentaOffline(_venta('v', 'c-nueva', 'Vidrio', '12'));
        expect(await estados(), {'v': 'PENDIENTE'});

        servidor.errores.clear();
        await repo.intentarSincronizar();
        expect(await estados(), {'v': 'SINCRONIZADA'});
      });
    }

    test('un 401 pide ingresar, no rechaza y no sigue enviando', () async {
      await encolarSinRed(_venta('a', 'c-vieja', 'Vidrio', '10'));
      await encolarSinRed(_venta('b', 'c-vieja', 'Vidrio', '10'));
      servidor.enviadas.clear();
      servidor.errores['a'] = () => problema(401, 'Vencida');
      final pideIngresar = expectLater(repo.sesionExpirada, emits(anything));

      await repo.intentarSincronizar();

      await pideIngresar;
      expect(token.valor, isNull);
      expect(servidor.enviadas, ['a']);
      expect(await estados(), {'a': 'PENDIENTE', 'b': 'PENDIENTE'});
    });

    test('un 5xx con tope libera la cola y se avisa', () async {
      await encolarSinRed(_venta('rota', 'c-vieja', 'Vidrio', '10'));
      await encolarSinRed(_venta('buena', 'c-vieja', 'Vidrio', '10'));
      servidor.errores['rota'] = () => problema(500, 'Se cayó');

      for (var i = 0; i < 7; i++) {
        await repo.intentarSincronizar();
      }
      expect(await estados(), {'rota': 'PENDIENTE', 'buena': 'PENDIENTE'});
      expect(await repo.observarVentasNoRegistradas().first, isEmpty);

      await repo.intentarSincronizar();
      expect(await estados(), {'rota': 'EN_ATENCION', 'buena': 'SINCRONIZADA'});
      final aviso = (await repo.observarVentasNoRegistradas().first).single;
      expect(aviso.id, 'rota');
      expect(aviso.rechazada, isFalse);
      expect(aviso.motivo, contains('ya no se reintenta'));
    });

    test('un error raro de una vieja no se le achaca a la nueva', () async {
      await encolarSinRed(_venta('vieja', 'c-vieja', 'Vidrio', '10'));
      servidor.errores['vieja'] = () => problema(304, 'Raro');

      // Si lanzara, la pantalla diría "No se pudo registrar" y el usuario
      // cargaría la venta otra vez, con otro id.
      expect(
        await repo.guardarVentaOffline(_venta('n', 'c-nueva', 'Vidrio', '12')),
        isNull,
      );
      expect(await estados(), {'vieja': 'PENDIENTE', 'n': 'PENDIENTE'});
    });

    test('sin red, una rechazada no se lista como comprobante', () async {
      servidor.errores['v'] = () => problema(422, 'No va');
      await repo.guardarVentaOffline(_venta('v', 'c-nueva', 'Vidrio', '12'));
      servidor.sinRed = true;
      expect(await repo.listarVentas(), isEmpty);
    });

    test('si el servidor sí la tenía, deja de avisarse', () async {
      await encolarSinRed(_venta('v', 'c-nueva', 'Vidrio', '12'));
      await db.marcarEnAtencion('v');
      servidor.registradas['v'] = {
        'id': 'v',
        'tipo': 'BOLETA',
        'estado': 'NUMERADA',
        'serie': 'B001',
        'correlativo': 1,
        'total': '24.00',
      };
      expect(await repo.observarVentasNoRegistradas().first, hasLength(1));
      await repo.listarVentas();
      expect(await repo.observarVentasNoRegistradas().first, isEmpty);
    });
  });

  group('pantallas', () {
    /// Dio y Drift trabajan con el reloj real y las animaciones con el de la
    /// prueba, así que se alternan los dos.
    Future<void> asentar(WidgetTester tester) async {
      for (var i = 0; i < 12; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 5)),
        );
        await tester.pump(const Duration(milliseconds: 100));
      }
    }

    Future<void> abrir(WidgetTester tester, String ruta) async {
      router.go(ruta);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [repositorioProvider.overrideWithValue(repo)],
          child: const FacturadorApp(),
        ),
      );
      await asentar(tester);
    }

    /// Desmonta y deja que Drift cierre sus consultas observadas.
    Future<void> cerrar(WidgetTester tester) async {
      await tester.pumpWidget(const SizedBox());
      await asentar(tester);
      await tester.runAsync(() async {
        await repo.dispose();
        await db.close();
      });
      await asentar(tester);
      router.go('/');
    }

    Future<void> cargarVentaNueva(WidgetTester tester) async {
      tester.view.physicalSize = const Size(1000, 3000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await abrir(tester, '/');
      await tester.tap(find.text('Nueva boleta'));
      await asentar(tester);
      await tester.tap(find.textContaining('Pedro Salas').first);
      await asentar(tester);
      await tester.tap(find.text('Silicona transparente'));
      await asentar(tester);
      await tester.tap(find.textContaining('Agregar').last);
      await asentar(tester);
      await tester.tap(find.text('Confirmar y guardar'));
      await asentar(tester);
    }

    testWidgets('la venta recién creada y rechazada lo dice, con el motivo', (
      tester,
    ) async {
      await tester.runAsync(preparar);
      servidor.errorPorDefecto = () => problema(422, 'Falta el DNI');
      await cargarVentaNueva(tester);

      expect(find.text('Esta venta no se registró'), findsOneWidget);
      expect(find.text('Venta rechazada por el servidor'), findsOneWidget);
      expect(find.text('Boleta · Pedro Salas · S/ 12.00'), findsOneWidget);
      expect(find.text('Motivo: Falta el DNI'), findsOneWidget);
      expect(find.textContaining('en cola de sincronización'), findsNothing);

      await tester.tap(find.text('Entendido'));
      await asentar(tester);
      expect(find.text('Confirmar y guardar'), findsOneWidget);
      await cerrar(tester);
    });

    testWidgets('el rechazo de una vieja no se muestra como de la nueva', (
      tester,
    ) async {
      await tester.runAsync(preparar);
      await tester.runAsync(
        () => encolarSinRed(_venta('vieja', 'c-vieja', 'Espejo', '45.50')),
      );
      servidor.errores['vieja'] = () => problema(422, 'Cliente dado de baja');
      await cargarVentaNueva(tester);

      expect(find.text('Esta venta no se registró'), findsNothing);
      expect(find.text('B001-00000001'), findsOneWidget);
      expect(find.textContaining('Cliente dado de baja'), findsNothing);

      router.go('/');
      await asentar(tester);
      expect(find.text('Boleta · Rosa Medina · S/ 91.00'), findsOneWidget);
      expect(find.text('Motivo: Cliente dado de baja'), findsOneWidget);
      await cerrar(tester);
    });

    testWidgets('un rechazo de fondo aparece solo en Inicio, y Ventas las '
        'detalla todas', (tester) async {
      await tester.runAsync(preparar);
      await tester.runAsync(
        () => encolarSinRed(_venta('v1', 'c-vieja', 'Espejo', '45.50')),
      );
      await tester.runAsync(
        () => encolarSinRed(_venta('v2', 'c-nueva', 'Vidrio bronce', '30')),
      );
      servidor.errores['v1'] = () => problema(422, 'Motivo uno');
      servidor.errores['v2'] = () => problema(422, 'Motivo dos');
      await abrir(tester, '/');
      expect(find.textContaining('Motivo:'), findsNothing);

      // Lo mismo que hace el temporizador de main.dart, sin tocar la pantalla.
      unawaited(repo.intentarSincronizar());
      await asentar(tester);

      expect(find.text('Motivo: Motivo dos'), findsOneWidget);
      expect(find.text('Boleta · Pedro Salas · S/ 60.00'), findsOneWidget);
      await tester.tap(find.text('Y 1 más sin registrar. Ver en Ventas'));
      await asentar(tester);

      expect(find.text('Boleta · Rosa Medina · S/ 91.00'), findsOneWidget);
      expect(find.text('Espejo'), findsOneWidget);
      expect(find.text('Motivo: Motivo uno'), findsOneWidget);
      expect(find.text('Boleta · Pedro Salas · S/ 60.00'), findsOneWidget);
      expect(find.text('Motivo: Motivo dos'), findsOneWidget);
      await cerrar(tester);
    });

    testWidgets('Ventas avisa también cuando hay comprobantes en la lista', (
      tester,
    ) async {
      await tester.runAsync(preparar);
      await tester.runAsync(
        () => encolarSinRed(_venta('mala', 'c-vieja', 'Espejo', '45.50')),
      );
      await tester.runAsync(
        () => encolarSinRed(_venta('buena', 'c-nueva', 'Vidrio', '12')),
      );
      servidor.errores['mala'] = () => problema(422, 'No va');
      await abrir(tester, '/ventas');

      expect(find.text('B001-00000001'), findsOneWidget);
      expect(find.text('Boleta · Rosa Medina · S/ 91.00'), findsOneWidget);
      expect(find.text('Motivo: No va'), findsOneWidget);
      await cerrar(tester);
    });

    testWidgets('el comprobante en cola que se rechaza deja de decir en cola', (
      tester,
    ) async {
      await tester.runAsync(preparar);
      servidor.sinRed = true;
      await cargarVentaNueva(tester);
      expect(find.textContaining('En cola'), findsOneWidget);

      servidor.sinRed = false;
      servidor.errorPorDefecto = () => problema(422, 'Falta el DNI');
      await tester.tap(find.text('Reintentar'));
      await asentar(tester);

      expect(find.text('Motivo: Falta el DNI'), findsOneWidget);
      expect(find.textContaining('En cola'), findsNothing);
      await cerrar(tester);
    });
  });
}
