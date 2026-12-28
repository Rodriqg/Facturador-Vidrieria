import 'package:decimal/decimal.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:uuid/uuid.dart';

import '../../core/calculos.dart';
import '../../core/modelos.dart';
import '../../core/repositorio.dart';

class NuevaVentaPage extends ConsumerStatefulWidget {
  const NuevaVentaPage({super.key, required this.tipo});
  final String tipo;
  @override
  ConsumerState<NuevaVentaPage> createState() => _NuevaVentaPageState();
}

class _NuevaVentaPageState extends ConsumerState<NuevaVentaPage> {
  final buscadorCliente = TextEditingController();
  final buscadorProducto = TextEditingController();
  final numeroCuotasController = TextEditingController(text: '3');
  // Estos cuatro son de la hoja de ítem, pero viven acá a propósito. El `await`
  // de showModalBottomSheet resuelve cuando ARRANCA el cierre, no cuando
  // termina: liberarlos ahí los mataba mientras la hoja seguía animándose y
  // reconstruyendo los TextField. Eso rompía el árbol a medio desactivar y
  // salía pantalla roja en framework.dart:6268 ('_dependents.isEmpty'), que es
  // la consecuencia; la causa real era "A TextEditingController was used after
  // being disposed".
  final ancho = TextEditingController();
  final alto = TextEditingController();
  final cantidad = TextEditingController();
  final precio = TextEditingController();
  Cliente? cliente;
  final items = <VentaItemNueva>[];
  final cantidades = <String, Decimal>{};
  FormaPago formaPago = FormaPago.CONTADO;
  // Fija mientras se arma la venta: si se recalculara al confirmar, pasada la
  // medianoche se enviarían fechas distintas de las que se vieron.
  DateTime fechaBaseCuotas = DateTime.now();
  // Vencimientos que el usuario cambió a mano, por índice de cuota.
  final fechasElegidas = <int, DateTime>{};

  TipoVenta get tipo => widget.tipo == 'factura'
      ? TipoVenta.FACTURA
      : widget.tipo == 'cotizacion'
      ? TipoVenta.COTIZACION
      : TipoVenta.BOLETA;

  String get titulo => tipo == TipoVenta.FACTURA
      ? 'Nueva factura'
      : tipo == TipoVenta.COTIZACION
      ? 'Nueva cotización'
      : 'Nueva boleta';

  @override
  void dispose() {
    buscadorCliente.dispose();
    buscadorProducto.dispose();
    numeroCuotasController.dispose();
    ancho.dispose();
    alto.dispose();
    cantidad.dispose();
    precio.dispose();
    super.dispose();
  }

  List<Decimal> get importes => items
      .map(
        (item) =>
            item.importeConIgv ??
            redondear2(
              (item.cantidad * (item.precioUnitarioConIgv ?? Decimal.zero)),
            ),
      )
      .toList();

  TotalesVenta get totales => calcularTotales(importesConIgv: importes);

  String? get errorCuotas =>
      errorNumeroCuotas(numeroCuotasController.text, totales.total);

  /// Única fuente de las cuotas: la pantalla muestra y `_confirmar` envía esto.
  List<Cuota> get cuotas {
    if (formaPago != FormaPago.CREDITO || errorCuotas != null) return const [];
    final montos = repartirMontosCuotas(
      totales.total,
      int.parse(numeroCuotasController.text.trim()),
    );
    return [
      for (var i = 0; i < montos.length; i++)
        Cuota(
          numero: i + 1,
          monto: montos[i],
          fechaVencimiento:
              fechasElegidas[i] ?? sumarMeses(fechaBaseCuotas, i + 1),
        ),
    ];
  }

  bool _cuotasValidas() {
    if (formaPago != FormaPago.CREDITO) return true;
    if (errorCuotas != null) return false;
    final fechas = [for (final cuota in cuotas) cuota.fechaVencimiento];
    final hoy = DateTime.now();
    return [
      for (var i = 0; i < fechas.length; i++) errorFechaCuota(fechas, i, hoy),
    ].every((error) => error == null);
  }

  Future<void> _cambiarFecha(int indice, DateTime actual) async {
    final hoy = DateTime.now();
    final manana = DateTime(hoy.year, hoy.month, hoy.day + 1);
    final elegida = await showDatePicker(
      context: context,
      initialDate: actual.isBefore(manana) ? manana : actual,
      firstDate: manana,
      lastDate: DateTime(hoy.year + 20, 12, 31),
      // Solo calendario: tipeada, 03/04 se presta a confundir día y mes.
      initialEntryMode: DatePickerEntryMode.calendarOnly,
      helpText: 'Vencimiento de la cuota ${indice + 1}',
      cancelText: 'Cancelar',
      confirmText: 'Aceptar',
      builder: (ctx, calendario) => Localizations.override(
        context: ctx,
        locale: const Locale('es', 'PE'),
        delegates: GlobalMaterialLocalizations.delegates,
        child: calendario,
      ),
    );
    if (elegida == null || !mounted) return;
    setState(() => fechasElegidas[indice] = elegida);
  }

  List<Widget> _filasCuotas() {
    final lista = cuotas;
    final fechas = [for (final cuota in lista) cuota.fechaVencimiento];
    final hoy = DateTime.now();
    final suma = lista.fold(Decimal.zero, (suma, cuota) => suma + cuota.monto);
    return [
      for (var i = 0; i < lista.length; i++)
        _filaCuota(lista[i], errorFechaCuota(fechas, i, hoy)),
      if (lista.isNotEmpty)
        Text('Suma de cuotas: S/ ${suma.toStringAsFixed(2)}'),
    ];
  }

  Widget _filaCuota(Cuota cuota, String? error) {
    final fecha = cuota.fechaVencimiento;
    final dia = fecha.day.toString().padLeft(2, '0');
    final mes = fecha.month.toString().padLeft(2, '0');
    return ListTile(
      leading: const Icon(Icons.edit_calendar),
      title: Text('Cuota ${cuota.numero}'),
      subtitle: Text(
        'Vence $dia/$mes/${fecha.year}${error == null ? '' : '\n$error'}',
        style: error == null
            ? null
            : TextStyle(color: Theme.of(context).colorScheme.error),
      ),
      trailing: Text('S/ ${cuota.monto.toStringAsFixed(2)}'),
      onTap: () => _cambiarFecha(cuota.numero - 1, fecha),
    );
  }

  void _validarFactura() {
    if (tipo == TipoVenta.FACTURA &&
        (cliente == null || cliente!.tipoDocumento != TipoDocumento.RUC)) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Una factura exige un cliente con RUC.')),
      );
      return;
    }
  }

  Future<void> _confirmar() async {
    _validarFactura();
    if (tipo == TipoVenta.FACTURA &&
        (cliente == null || cliente!.tipoDocumento != TipoDocumento.RUC)) {
      return;
    }
    if (cliente == null) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('Selecciona un cliente.')));
      return;
    }
    if (items.isEmpty) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('Agrega al menos un ítem.')));
      return;
    }
    if (tipo == TipoVenta.BOLETA &&
        cliente!.tipoDocumento == TipoDocumento.SIN_DOCUMENTO &&
        totales.total > Decimal.parse('700.00')) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Desde S/ 700.01 una boleta exige DNI, RUC o CE.'),
        ),
      );
      return;
    }
    if (!_cuotasValidas()) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Revisa las cuotas antes de confirmar.')),
      );
      return;
    }
    if (totales.total > Decimal.parse('2000.00')) {
      await showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Aviso de bancarización'),
          content: const Text(
            'El pago supera S/ 2,000.00. Recuerda usar un medio bancario. '
            'Este aviso no bloquea la venta.',
          ),
          actions: [
            FilledButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Entendido'),
            ),
          ],
        ),
      );
    }
    final venta = VentaNueva(
      id: const Uuid().v4(),
      tipo: tipo,
      clienteId: cliente!.id,
      formaPago: formaPago,
      items: items,
      cuotas: cuotas,
      usarDireccion: cliente!.direccion == null ? 'EMISOR' : 'CLIENTE',
      creadoOfflineEn: DateTime.now().toUtc(),
    );
    ComprobanteVenta? comprobante;
    try {
      comprobante = await ref
          .read(repositorioProvider)
          .guardarVentaOffline(venta);
    } catch (error) {
      // Sin esto el error se perdía y el botón parecía muerto: la venta
      // quedaba en la cola local y nadie se enteraba de por qué.
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('No se pudo registrar la venta: $error'),
          duration: const Duration(seconds: 6),
        ),
      );
      return;
    }
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('Venta guardada localmente y en cola de sincronización.'),
      ),
    );
    context.push(
      '/comprobante',
      // Si alcanzó a sincronizar, va el comprobante del servidor con su serie
      // y correlativo. Si quedó en la cola, el de acá, que no tiene número
      // porque todavía no existe.
      extra:
          comprobante ??
          ComprobanteVenta(
            id: venta.id,
            tipo: venta.tipo,
            total: totales.total,
            estado: EstadoComprobante.EN_COLA,
          ),
    );
  }

  Future<void> _agregarItem(Producto producto) async {
    ancho.clear();
    alto.clear();
    cantidad.text = '1';
    precio.text = producto.tipoPrecio == TipoPrecio.POR_PIE2
        ? ''
        : producto.precioConIgv.toStringAsFixed(2);
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setModal) {
          Decimal? anchoDecimal;
          Decimal? altoDecimal;
          Decimal? pie2;
          Decimal? sugerido;
          Decimal? cantidadDecimal;
          Decimal? precioActual;
          Decimal totalActual = Decimal.zero;

          if (producto.tipoPrecio == TipoPrecio.POR_PIE2) {
            try {
              final valor = Decimal.parse(ancho.text.replaceAll(',', '.'));
              if (valor > Decimal.zero) anchoDecimal = valor;
            } catch (_) {}
            try {
              final valor = Decimal.parse(alto.text.replaceAll(',', '.'));
              if (valor > Decimal.zero) altoDecimal = valor;
            } catch (_) {}
            if (anchoDecimal != null && altoDecimal != null) {
              pie2 = round4(anchoDecimal, altoDecimal);
              sugerido = precioSugeridoPie2(
                anchoCm: anchoDecimal,
                altoCm: altoDecimal,
                precioPie2: producto.precioConIgv,
                redondeoPaso: Decimal.parse('1.00'),
                clienteFrecuente: cliente?.frecuente ?? false,
              );
            }
          }
          try {
            cantidadDecimal = Decimal.parse(cantidad.text.replaceAll(',', '.'));
          } catch (_) {}
          try {
            precioActual = Decimal.parse(precio.text.replaceAll(',', '.'));
          } catch (_) {}
          if (cantidadDecimal != null &&
              cantidadDecimal > Decimal.zero &&
              precioActual != null) {
            totalActual = redondear2(cantidadDecimal * precioActual);
          }

          return Padding(
            padding: EdgeInsets.fromLTRB(
              16,
              16,
              16,
              16 + MediaQuery.viewInsetsOf(ctx).bottom,
            ),
            child: SizedBox(
              height: MediaQuery.sizeOf(ctx).height * 0.92,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    producto.nombre,
                    style: Theme.of(ctx).textTheme.titleLarge,
                  ),
                  if (producto.tipoPrecio == TipoPrecio.POR_PIE2) ...[
                    const SizedBox(height: 4),
                    Text(
                      'Precio del pie²: S/ '
                      '${producto.precioConIgv.toStringAsFixed(2)}',
                    ),
                  ],
                  const SizedBox(height: 12),
                  Expanded(
                    child: SingleChildScrollView(
                      child: Column(
                        children: [
                          if (producto.tipoPrecio == TipoPrecio.POR_PIE2) ...[
                            TextField(
                              controller: ancho,
                              keyboardType:
                                  const TextInputType.numberWithOptions(
                                    decimal: true,
                                  ),
                              decoration: const InputDecoration(
                                labelText: 'Ancho (cm)',
                              ),
                              onChanged: (_) => setModal(() {}),
                            ),
                            TextField(
                              controller: alto,
                              keyboardType:
                                  const TextInputType.numberWithOptions(
                                    decimal: true,
                                  ),
                              decoration: const InputDecoration(
                                labelText: 'Alto (cm)',
                              ),
                              onChanged: (_) => setModal(() {}),
                            ),
                            if (pie2 != null)
                              Text('Pie²: ${pie2.toStringAsFixed(4)}'),
                            if (sugerido != null) ...[
                              Text(
                                'Precio sugerido: S/ '
                                '${sugerido.toStringAsFixed(2)}',
                              ),
                              TextButton(
                                onPressed: () => setModal(
                                  () => precio.text = sugerido!.toStringAsFixed(
                                    2,
                                  ),
                                ),
                                child: const Text('Usar sugerido'),
                              ),
                            ],
                            Text('Total: S/ ${totalActual.toStringAsFixed(2)}'),
                          ],
                          TextField(
                            controller: cantidad,
                            keyboardType: const TextInputType.numberWithOptions(
                              decimal: true,
                            ),
                            decoration: const InputDecoration(
                              labelText: 'Cantidad',
                            ),
                            onChanged: (_) => setModal(() {}),
                          ),
                          TextField(
                            controller: precio,
                            keyboardType: const TextInputType.numberWithOptions(
                              decimal: true,
                            ),
                            decoration: const InputDecoration(
                              labelText: 'Precio unitario con IGV (S/)',
                            ),
                            onChanged: (_) => setModal(() {}),
                          ),
                          if (producto.tipoPrecio == TipoPrecio.POR_UNIDAD)
                            Text('Total: S/ ${totalActual.toStringAsFixed(2)}'),
                        ],
                      ),
                    ),
                  ),
                  FilledButton(
                    onPressed: () {
                      try {
                        final cantidadValor = Decimal.parse(
                          cantidad.text.replaceAll(',', '.'),
                        );
                        final precioValor = Decimal.parse(
                          precio.text.replaceAll(',', '.'),
                        );
                        final item = VentaItemNueva(
                          productoId: producto.id,
                          descripcion: producto.nombre,
                          unidadSunat: producto.unidadSunat,
                          anchoCm: producto.tipoPrecio == TipoPrecio.POR_PIE2
                              ? Decimal.parse(ancho.text.replaceAll(',', '.'))
                              : null,
                          altoCm: producto.tipoPrecio == TipoPrecio.POR_PIE2
                              ? Decimal.parse(alto.text.replaceAll(',', '.'))
                              : null,
                          cantidad: cantidadValor,
                          modoPrecio: ModoPrecio.UNITARIO,
                          precioUnitarioConIgv: precioValor,
                          importeConIgv: redondear2(
                            cantidadValor * precioValor,
                          ),
                        );
                        setState(() => items.add(item));
                        Navigator.pop(ctx);
                      } catch (_) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(
                            content: Text('Revisa cantidad y precio.'),
                          ),
                        );
                      }
                    },
                    child: const Text('Agregar ítem'),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final repo = ref.watch(repositorioProvider);
    final clientes = repo.buscarClientes(buscadorCliente.text);
    final productos = repo.buscarProductos(buscadorProducto.text);
    final total = totales;
    return Scaffold(
      appBar: AppBar(title: Text(titulo)),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          TextField(
            controller: buscadorCliente,
            onChanged: (_) => setState(() {}),
            decoration: const InputDecoration(
              labelText: 'Buscar cliente',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 8),
          RadioGroup<Cliente>(
            groupValue: cliente,
            onChanged: (valor) => setState(() => cliente = valor),
            child: Column(
              children: [
                for (final candidato in clientes)
                  RadioListTile<Cliente>(
                    value: candidato,
                    title: Text(candidato.nombre),
                    subtitle: Text(
                      '${candidato.tipoDocumento.name} · '
                      '${candidato.numeroDocumento ?? 'Sin documento'}',
                    ),
                  ),
              ],
            ),
          ),
          const Divider(),
          TextField(
            controller: buscadorProducto,
            onChanged: (_) => setState(() {}),
            decoration: const InputDecoration(
              labelText: 'Buscar producto',
              border: OutlineInputBorder(),
            ),
          ),
          for (final producto in productos)
            ListTile(
              title: Text(producto.nombre),
              subtitle: Text('S/ ${producto.precioConIgv.toStringAsFixed(2)}'),
              trailing: const Icon(Icons.add_circle),
              onTap: () => _agregarItem(producto),
            ),
          const Divider(),
          Text(
            'Ítems: ${items.length}',
            style: Theme.of(context).textTheme.titleMedium,
          ),
          for (final item in items)
            ListTile(
              title: Text(item.descripcion),
              subtitle: Text(
                '${item.cantidad} × S/ '
                '${item.precioUnitarioConIgv?.toStringAsFixed(2) ?? '0.00'}',
              ),
              trailing: Text(
                'S/ ${item.importeConIgv?.toStringAsFixed(2) ?? '0.00'}',
              ),
            ),
          const Divider(),
          Text('Op. gravada: S/ ${total.opGravada.toStringAsFixed(2)}'),
          Text('IGV: S/ ${total.igv.toStringAsFixed(2)}'),
          Text(
            'TOTAL: S/ ${total.total.toStringAsFixed(2)}',
            style: Theme.of(context).textTheme.headlineSmall,
          ),
          const SizedBox(height: 12),
          DropdownButtonFormField<FormaPago>(
            initialValue: formaPago,
            decoration: const InputDecoration(labelText: 'Forma de pago'),
            items: const [
              DropdownMenuItem(
                value: FormaPago.CONTADO,
                child: Text('Contado'),
              ),
              DropdownMenuItem(
                value: FormaPago.CREDITO,
                child: Text('Crédito'),
              ),
            ],
            onChanged: (valor) => setState(() {
              formaPago = valor!;
              fechaBaseCuotas = DateTime.now();
            }),
          ),
          if (formaPago == FormaPago.CREDITO) ...[
            const SizedBox(height: 12),
            TextField(
              controller: numeroCuotasController,
              keyboardType: TextInputType.number,
              decoration: InputDecoration(
                labelText: 'Número de cuotas',
                helperText: 'Mínimo 1, máximo $maximoCuotas',
                errorText: errorCuotas,
                errorMaxLines: 2,
              ),
              // Otro número de cuotas es otra propuesta: fechas nuevas.
              onChanged: (_) => setState(fechasElegidas.clear),
            ),
            ..._filasCuotas(),
          ],
          const SizedBox(height: 12),
          FilledButton(
            onPressed: _confirmar,
            child: const Text('Confirmar y guardar'),
          ),
        ],
      ),
    );
  }
}
