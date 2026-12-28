import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:decimal/decimal.dart';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:facturador/core/db/base_datos.dart';
import 'package:facturador/core/modelos.dart';
import 'package:facturador/core/repositorio.dart';
import 'package:facturador/core/repositorio_http.dart';
import 'package:facturador/main.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

// Todo corre contra el RepositorioHttp de producción; lo único falso es la red.

class _Token implements AlmacenToken {
  @override
  Future<String?> leer() async => 'jwt';
  @override
  Future<void> guardar(String token) async {}
  @override
  Future<void> borrar() async {}
}

class _Red implements HttpClientAdapter {
  /// Una respuesta por pedido, en orden; la última se repite.
  final respuestas = <FutureOr<ResponseBody> Function(RequestOptions)>[];
  final solicitudes = <RequestOptions>[];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    solicitudes.add(options);
    final responder = respuestas.length > 1
        ? respuestas.removeAt(0)
        : respuestas.single;
    return responder(options);
  }

  @override
  void close({bool force = false}) {}
}

ResponseBody _json(int estado, Object cuerpo) => ResponseBody.fromString(
  jsonEncode(cuerpo),
  estado,
  headers: {
    Headers.contentTypeHeader: [
      estado < 400 ? 'application/json' : 'application/problem+json',
    ],
  },
);

ResponseBody _creado(RequestOptions _) => _json(201, <String, Object>{});

/// Misma forma que `ErroresApi.java`.
ResponseBody Function(RequestOptions) _rechazo(
  int estado,
  String detalle, [
  Map<String, String> campos = const {},
]) =>
    (_) => _json(estado, {
      'title': 'Error',
      'status': estado,
      'detail': detalle,
      'codigo': estado == 409 ? 'CONFLICTO' : 'DATOS_INVALIDOS',
      'errores': [
        for (final campo in campos.entries)
          {'campo': campo.key, 'mensaje': campo.value},
      ],
    });

ResponseBody _sinRed(RequestOptions opciones) =>
    throw DioException.connectionError(
      requestOptions: opciones,
      reason: 'sin red',
    );

(RepositorioHttp, _Red) _repositorio() {
  final red = _Red();
  final db = AppDatabase(NativeDatabase.memory());
  addTearDown(db.close);
  final repo = RepositorioHttp(
    db: db,
    dio: Dio(BaseOptions(baseUrl: 'https://api.example.test/api/v1'))
      ..httpClientAdapter = red,
    almacenToken: _Token(),
  );
  addTearDown(repo.dispose);
  return (repo, red);
}

final _hoja = find.byType(BottomSheet);
Finder _enHoja(String texto) =>
    find.descendant(of: _hoja, matching: find.textContaining(texto));
Finder _campo(String etiqueta) => find.widgetWithText(TextField, etiqueta);
Finder _errorDeCampo(String etiqueta, String error) => find.descendant(
  of: find.descendant(of: _hoja, matching: _campo(etiqueta)),
  matching: find.text(error),
);

/// Desmonta la app dentro de la prueba. Drift difiere con un `Timer` el cierre
/// de cada consulta observada (Inicio puede tener una); si el árbol lo desmonta
/// el final de la prueba, ese Timer queda en un reloj falso que ya nadie avanza y
/// `db.close()` lo espera para siempre.
void _prueba(String nombre, Future<void> Function(WidgetTester) cuerpo) =>
    testWidgets(nombre, (tester) async {
      try {
        await cuerpo(tester);
      } finally {
        await tester.pumpWidget(const SizedBox());
        // Con duración: `pump()` a secas no avanza el reloj ni dispara Timers.
        await tester.pump(Duration.zero);
      }
    });

/// Lo que cambia entre las dos pantallas.
class _Caso {
  const _Caso({
    required this.nombre,
    required this.ruta,
    required this.etiquetaNombre,
    required this.otros,
    required this.duplicado,
    required this.camposJava,
    required this.enLista,
  });
  final String nombre;
  final String ruta;
  final String etiquetaNombre;
  final Map<String, String> otros;
  final String duplicado;

  /// Etiqueta visible → nombre con que lo informa el backend.
  final Map<String, String> camposJava;
  final List<String> Function(Repositorio) enLista;
}

final _casos = [
  _Caso(
    nombre: 'cliente',
    ruta: '/clientes',
    etiquetaNombre: 'Nombre o razón social',
    otros: const {
      'Número de documento': '12345678',
      'Teléfono (opcional)': '987654321',
    },
    duplicado: 'El documento ya está registrado',
    camposJava: const {
      'Número de documento': 'numeroDocumento',
      'Nombre o razón social': 'nombre',
      'Dirección (opcional)': 'direccion',
      'Teléfono (opcional)': 'telefono',
    },
    enLista: (r) => [for (final c in r.buscarClientes('')) c.nombre],
  ),
  _Caso(
    nombre: 'producto',
    ruta: '/productos',
    etiquetaNombre: 'Nombre',
    otros: const {
      'Código (opcional)': 'V001',
      'Precio por unidad (S/)': '25.50',
    },
    duplicado: 'El dato ya está registrado',
    camposJava: const {
      'Nombre': 'nombre',
      'Código (opcional)': 'codigo',
      'Precio por unidad (S/)': 'precioConIgv',
    },
    enLista: (r) => [for (final p in r.buscarProductos('')) p.nombre],
  ),
];

/// La app con el formulario de alta abierto y vacío.
Future<(RepositorioHttp, _Red)> _abrirNuevo(
  WidgetTester tester,
  _Caso caso, {
  Repositorio? otro,
}) async {
  final (repo, red) = _repositorio();
  await tester.pumpWidget(
    ProviderScope(
      overrides: [repositorioProvider.overrideWithValue(otro ?? repo)],
      child: const FacturadorApp(),
    ),
  );
  router.go(caso.ruta);
  await tester.pumpAndSettle();
  await tester.tap(find.text('Agregar'));
  await tester.pumpAndSettle();
  return (repo, red);
}

void main() {
  for (final caso in _casos) {
    group(caso.nombre, () {
      Future<(RepositorioHttp, _Red)> abrirYLlenar(
        WidgetTester tester, {
        Repositorio? otro,
      }) async {
        final (repo, red) = await _abrirNuevo(tester, caso, otro: otro);
        await tester.enterText(_campo(caso.etiquetaNombre), 'Primero');
        for (final MapEntry(:key, :value) in caso.otros.entries) {
          await tester.enterText(_campo(key), value);
        }
        return (repo, red);
      }

      Future<void> guardar(WidgetTester tester) async {
        await tester.tap(find.text('Guardar'));
        await tester.pumpAndSettle();
      }

      void sigueAbiertaConLoEscrito() {
        expect(_hoja, findsOneWidget);
        expect(find.byType(SnackBar), findsNothing);
        expect(_enHoja('Primero'), findsOneWidget);
        for (final escrito in caso.otros.values) {
          expect(_enHoja(escrito), findsOneWidget);
        }
      }

      _prueba('un duplicado se explica dentro de la hoja, y corregir '
          'y reintentar lo crea con POST', (tester) async {
        final (repo, red) = await abrirYLlenar(tester);
        red.respuestas.addAll([_rechazo(409, caso.duplicado), _creado]);
        await guardar(tester);

        expect(_enHoja(caso.duplicado), findsOneWidget);
        // Fuera del scroll de los campos: se ve sin desplazarlos.
        expect(
          find.descendant(
            of: find.ancestor(
              of: _campo(caso.etiquetaNombre),
              matching: find.byType(SingleChildScrollView),
            ),
            matching: find.text(caso.duplicado),
          ),
          findsNothing,
        );
        expect(_enHoja(caso.duplicado).hitTestable(), findsOneWidget);
        sigueAbiertaConLoEscrito();
        expect(caso.enLista(repo), isEmpty);

        await tester.enterText(_campo(caso.etiquetaNombre), 'Corregido');
        await guardar(tester);

        expect(_hoja, findsNothing);
        expect(find.text(caso.duplicado), findsNothing);
        expect(find.text('Corregido'), findsOneWidget);
        expect(caso.enLista(repo), ['Corregido']);
        expect(red.solicitudes.map((s) => s.method), ['POST', 'POST']);
        // Mismo id: si la respuesta se perdió, el servidor no crea otro.
        expect(
          red.solicitudes.map((s) => (s.data as Map)['id']).toSet(),
          hasLength(1),
        );
      });

      _prueba('el error de un campo va junto a ese campo y se borra '
          'al reintentar', (tester) async {
        final (_, red) = await abrirYLlenar(tester);
        final segunda = Completer<ResponseBody>();
        red.respuestas.addAll([
          _rechazo(400, 'Revise los campos indicados', {
            for (final java in caso.camposJava.values) java: 'mal $java',
            'otroDato': 'está mal',
          }),
          (_) => segunda.future,
        ]);
        await guardar(tester);

        for (final MapEntry(:key, :value) in caso.camposJava.entries) {
          expect(_errorDeCampo(key, 'mal $value'), findsOneWidget);
        }
        // Un campo que el formulario no tiene no se pierde; los que sí tiene no
        // se repiten abajo.
        expect(
          find.text('Revise los campos indicados\notro_dato: está mal'),
          findsOneWidget,
        );
        sigueAbiertaConLoEscrito();

        await guardar(tester);
        // El reintento todavía no contestó y el error viejo ya no está.
        expect(_enHoja('mal '), findsNothing);
        expect(_enHoja('Revise los campos'), findsNothing);
        segunda.complete(_json(201, <String, Object>{}));
        await tester.pumpAndSettle();
        expect(_hoja, findsNothing);
      });

      _prueba('sin conexión avisa dentro de la hoja y no guarda', (
        tester,
      ) async {
        final (repo, red) = await abrirYLlenar(tester);
        red.respuestas.addAll([_sinRed, _creado]);
        await guardar(tester);

        expect(_enHoja('No hay conexión'), findsOneWidget);
        sigueAbiertaConLoEscrito();
        expect(caso.enLista(repo), isEmpty);

        await guardar(tester);
        expect(_hoja, findsNothing);
        expect(caso.enLista(repo), ['Primero']);
      });

      _prueba('un error inesperado también se ve en la hoja', (tester) async {
        // Falla con algo que no es un ErrorApi.
        await abrirYLlenar(tester, otro: _RepositorioRoto());
        await guardar(tester);

        expect(_enHoja('No se pudo guardar'), findsOneWidget);
        sigueAbiertaConLoEscrito();
      });

      _prueba('dos toques seguidos mandan un solo pedido', (tester) async {
        final (repo, red) = await abrirYLlenar(tester);
        final respuesta = Completer<ResponseBody>();
        red.respuestas.add((_) => respuesta.future);

        // Sin redibujar en el medio, y otra vez ya redibujado.
        await tester.tap(find.text('Guardar'));
        await tester.tap(find.text('Guardar'));
        await tester.pump();
        await tester.tap(find.text('Guardar'));
        await tester.pump();
        expect(
          tester
              .widget<FilledButton>(
                find.widgetWithText(FilledButton, 'Guardar'),
              )
              .onPressed,
          isNull,
        );
        respuesta.complete(_json(201, <String, Object>{}));
        await tester.pumpAndSettle();

        expect(red.solicitudes, hasLength(1));
        expect(caso.enLista(repo), ['Primero']);
      });

      _prueba('si la respuesta llega mientras la hoja se cierra, no saca '
          'también la página', (tester) async {
        final (_, red) = await abrirYLlenar(tester);
        final respuesta = Completer<ResponseBody>();
        red.respuestas.add((_) => respuesta.future);
        await tester.tap(find.text('Guardar'));
        await tester.pump();
        await tester.tap(find.text('Cancelar'));
        await tester.pump(const Duration(milliseconds: 20));
        respuesta.complete(_json(201, <String, Object>{}));
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(find.text('Agregar'), findsOneWidget);
        expect(find.text('Primero'), findsOneWidget);
      });

      _prueba('si canceló y después llega el rechazo, no pasa nada', (
        tester,
      ) async {
        final (repo, red) = await abrirYLlenar(tester);
        final respuesta = Completer<ResponseBody>();
        red.respuestas.add((_) => respuesta.future);
        await tester.tap(find.text('Guardar'));
        await tester.pump();
        await tester.tap(find.text('Cancelar'));
        await tester.pumpAndSettle();
        respuesta.complete(_rechazo(409, caso.duplicado)(RequestOptions()));
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(red.solicitudes, hasLength(1));
        expect(find.text('Agregar'), findsOneWidget);
        expect(caso.enLista(repo), isEmpty);
      });

      _prueba('con pantalla chica y letra grande, un mensaje largo no saca '
          'los botones', (tester) async {
        final (_, red) = await abrirYLlenar(tester);
        tester.view.physicalSize = const Size(320, 568);
        tester.view.devicePixelRatio = 1;
        tester.platformDispatcher.textScaleFactorTestValue = 2;
        addTearDown(tester.view.reset);
        addTearDown(tester.platformDispatcher.clearAllTestValues);
        final largo = 'No se puede guardar así. ' * 6;
        red.respuestas.add(_rechazo(422, largo));
        await tester.pumpAndSettle();
        await guardar(tester);

        expect(tester.takeException(), isNull);
        final pantalla = Offset.zero & const Size(320, 568);
        for (final boton in ['Cancelar', 'Guardar']) {
          expect(_enHoja(boton).hitTestable(), findsOneWidget);
          final caja = tester.getRect(_enHoja(boton));
          expect(pantalla.expandToInclude(caja), pantalla);
        }
        // El mensaje se lee desde el principio, al menos una línea entera, y el
        // resto desplazándolo.
        final visible = tester.getRect(
          find.ancestor(
            of: _enHoja(largo),
            matching: find.byType(SingleChildScrollView),
          ),
        );
        expect(tester.getRect(_enHoja(largo)).top, visible.top);
        expect(visible.height, greaterThan(14 * 2 * 1.5));
        expect(pantalla.expandToInclude(visible), pantalla);
      });

      _prueba('si el intento anterior sí se había guardado con otros datos, '
          'dice cómo seguir', (tester) async {
        final (repo, red) = await abrirYLlenar(tester);
        red.respuestas.addAll([
          _sinRed,
          _rechazo(409, 'El id ya existe con otro contenido'),
        ]);
        await guardar(tester);
        await tester.enterText(_campo(caso.etiquetaNombre), 'Corregido');
        await guardar(tester);

        expect(_enHoja('Ya se guardó en un intento anterior'), findsOneWidget);
        expect(_enHoja('El id ya existe'), findsNothing);
        expect(caso.enLista(repo), isEmpty);
      });
    });
  }

  _prueba('cliente sin nombre: el aviso va junto al campo y no se envía', (
    tester,
  ) async {
    final (_, red) = await _abrirNuevo(tester, _casos.first);
    await tester.enterText(_campo('Número de documento'), '12345678');
    await tester.tap(find.text('Guardar'));
    await tester.pumpAndSettle();

    expect(
      _errorDeCampo('Nombre o razón social', 'Escribe el nombre del cliente.'),
      findsOneWidget,
    );
    expect(red.solicitudes, isEmpty);
  });

  _prueba('sin documento, un error de ese campo oculto va al mensaje general', (
    tester,
  ) async {
    final (_, red) = await _abrirNuevo(tester, _casos.first);
    await tester.tap(find.text('DNI'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('SIN_DOCUMENTO').last);
    await tester.pumpAndSettle();
    await tester.enterText(_campo('Nombre o razón social'), 'Primero');
    red.respuestas.add(
      _rechazo(400, 'Revise los campos indicados', {
        'numeroDocumento': 'no corresponde',
      }),
    );
    await tester.tap(find.text('Guardar'));
    await tester.pumpAndSettle();

    expect(_enHoja('numero_documento: no corresponde'), findsOneWidget);
  });

  final fecha = DateTime.utc(2026, 12, 12);
  Cliente cliente(String nombre) => Cliente(
    id: 'c-1',
    tipoDocumento: TipoDocumento.DNI,
    numeroDocumento: '12345678',
    nombre: nombre,
    creadoEn: fecha,
    actualizadoEn: fecha,
  );
  Producto producto(String precio) => Producto(
    id: 'p-1',
    nombre: 'Espejo',
    tipoPrecio: TipoPrecio.POR_UNIDAD,
    precioConIgv: Decimal.parse(precio),
    creadoEn: fecha,
    actualizadoEn: fecha,
  );

  test('una edición rechazada conserva el valor anterior', () async {
    final (repo, red) = _repositorio();
    red.respuestas.add(_creado);
    await repo.guardarCliente(cliente('Anterior'));
    await repo.guardarProducto(producto('10.00'));

    red.respuestas
      ..clear()
      ..add(_rechazo(400, 'Revise los campos indicados'));
    await expectLater(
      repo.guardarCliente(cliente('Rechazado')),
      throwsA(isA<ErrorApi>()),
    );
    await expectLater(
      repo.guardarProducto(producto('99.00')),
      throwsA(isA<ErrorApi>()),
    );

    expect(red.solicitudes.map((s) => s.method), [
      'POST',
      'POST',
      'PATCH',
      'PATCH',
    ]);
    expect(repo.buscarClientes('').single.nombre, 'Anterior');
    expect(
      repo.buscarProductos('').single.precioConIgv,
      Decimal.parse('10.00'),
    );
    // Sin esto el validador del backend redacta en el idioma del servidor.
    expect(
      red.solicitudes.map((s) => s.headers['Accept-Language']),
      everyElement('es'),
    );
  });

  test('las otras pantallas siguen viendo el 409 genérico', () async {
    final (repo, red) = _repositorio();
    red.respuestas.add(_rechazo(409, 'detalle interno'));
    await expectLater(
      repo.obtenerVenta('v-1'),
      throwsA(
        isA<ErrorApi>().having(
          (e) => e.mensaje,
          'mensaje',
          'El servidor detectó un conflicto con los datos.',
        ),
      ),
    );
  });
}

class _RepositorioRoto extends RepositorioMemoria {
  @override
  Future<void> guardarCliente(Cliente c) async => throw StateError('roto');
  @override
  Future<void> guardarProducto(Producto p) async => throw StateError('roto');
}
