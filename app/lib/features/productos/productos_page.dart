import 'package:decimal/decimal.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';
import '../../core/modelos.dart';
import '../../core/repositorio.dart';
import '../../core/repositorio_http.dart' show ErrorApi;

Producto productoConCambiosDelFormulario({
  required Producto? original,
  required String id,
  required String? codigo,
  required String nombre,
  required TipoPrecio tipoPrecio,
  required Decimal precioConIgv,
  required DateTime ahora,
}) => Producto(
  id: id,
  codigo: codigo,
  nombre: nombre,
  tipoPrecio: tipoPrecio,
  precioConIgv: precioConIgv,
  unidadSunat: original?.unidadSunat ?? UnidadSunat.UNIDAD,
  activo: original?.activo ?? true,
  creadoEn: original?.creadoEn ?? ahora,
  actualizadoEn: ahora,
);

class ProductosPage extends ConsumerStatefulWidget {
  const ProductosPage({super.key});
  @override
  ConsumerState<ProductosPage> createState() => _ProductosPageState();
}

class _ProductosPageState extends ConsumerState<ProductosPage> {
  final search = TextEditingController();
  @override
  Widget build(BuildContext context) {
    final repo = ref.watch(repositorioProvider);
    return Scaffold(
      appBar: AppBar(title: const Text('Productos')),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => _editar(),
        icon: const Icon(Icons.add),
        label: const Text('Agregar'),
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(16),
            child: TextField(
              controller: search,
              onChanged: (_) => setState(() {}),
              decoration: const InputDecoration(
                prefixIcon: Icon(Icons.search),
                labelText: 'Buscar producto',
                border: OutlineInputBorder(),
              ),
            ),
          ),
          Expanded(
            child: ListView(
              children: [
                for (final p in repo.buscarProductos(search.text))
                  ListTile(
                    title: Text(p.nombre),
                    subtitle: Text(
                      '${p.tipoPrecio == TipoPrecio.POR_PIE2 ? 'Precio del pie²' : 'Precio por unidad'} · S/ ${p.precioConIgv.toStringAsFixed(2)}',
                    ),
                    trailing: const Icon(Icons.edit),
                    onTap: () => _editar(p),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _editar([Producto? original]) async {
    final nombre = TextEditingController(text: original?.nombre);
    final codigo = TextEditingController(text: original?.codigo);
    final precio = TextEditingController(
      text: original?.precioConIgv.toStringAsFixed(2) ?? '',
    );
    var tipo = original?.tipoPrecio ?? TipoPrecio.POR_UNIDAD;
    // Por nombre de campo del contrato, igual que `ErrorApi.campos`.
    var errores = const <String, String>{};
    String? errorGeneral;
    var guardando = false;
    // Un solo id por hoja: si la respuesta se pierde, el reintento es idempotente
    // y no crea otro.
    final id = original?.id ?? const Uuid().v4();
    final repo = ref.read(repositorioProvider);
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setModal) => SizedBox(
          height: MediaQuery.sizeOf(ctx).height * 0.92,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
                child: Text(
                  original == null ? 'Nuevo producto' : 'Editar producto',
                  style: Theme.of(ctx).textTheme.titleLarge,
                ),
              ),
              Expanded(
                child: LayoutBuilder(
                  builder: (_, espacio) => Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Expanded(
                        child: SingleChildScrollView(
                          padding: const EdgeInsets.symmetric(horizontal: 16),
                          child: Column(
                            children: [
                              TextField(
                                controller: nombre,
                                decoration: InputDecoration(
                                  labelText: 'Nombre',
                                  errorText: errores['nombre'],
                                ),
                              ),
                              TextField(
                                controller: codigo,
                                decoration: InputDecoration(
                                  labelText: 'Código (opcional)',
                                  errorText: errores['codigo'],
                                ),
                              ),
                              DropdownButtonFormField<TipoPrecio>(
                                initialValue: tipo,
                                isExpanded: true,
                                decoration: const InputDecoration(
                                  labelText: 'Tipo de precio',
                                ),
                                items: const [
                                  DropdownMenuItem(
                                    value: TipoPrecio.POR_UNIDAD,
                                    child: Text('Por unidad'),
                                  ),
                                  DropdownMenuItem(
                                    value: TipoPrecio.POR_PIE2,
                                    child: Text('Por pie²'),
                                  ),
                                ],
                                onChanged: (v) => setModal(() => tipo = v!),
                              ),
                              TextField(
                                controller: precio,
                                keyboardType:
                                    const TextInputType.numberWithOptions(
                                      decimal: true,
                                    ),
                                decoration: InputDecoration(
                                  labelText: tipo == TipoPrecio.POR_PIE2
                                      ? 'Precio del pie² (S/)'
                                      : 'Precio por unidad (S/)',
                                  errorText: errores['precio_con_igv'],
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                      // Fuera del scroll del formulario, junto a los botones.
                      if (errorGeneral != null)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                          // Con tope: un mensaje largo con letra grande no puede empujar
                          // los botones fuera de la hoja.
                          child: ConstrainedBox(
                            constraints: BoxConstraints(
                              maxHeight: espacio.maxHeight * 0.6,
                            ),
                            child: SingleChildScrollView(
                              child: Text(
                                errorGeneral!,
                                style: TextStyle(
                                  color: Theme.of(ctx).colorScheme.error,
                                ),
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
                child: Row(
                  children: [
                    Expanded(
                      child: OutlinedButton(
                        onPressed: () => Navigator.pop(ctx),
                        child: const Text('Cancelar'),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: FilledButton(
                        onPressed: guardando
                            ? null
                            : () async {
                                // Dos toques pueden llegar antes del redibujado.
                                if (guardando) return;
                                Decimal? valor;
                                try {
                                  valor = Decimal.parse(
                                    precio.text.replaceAll(',', '.'),
                                  );
                                } catch (_) {
                                  valor = null;
                                }
                                final errNombre = nombre.text.trim().isEmpty
                                    ? 'Escribe el nombre del producto.'
                                    : null;
                                final errPrecio =
                                    valor == null || valor < Decimal.zero
                                    ? 'Escribe un precio válido.'
                                    : null;
                                setModal(() {
                                  errores = {
                                    if (errNombre != null) 'nombre': errNombre,
                                    if (errPrecio != null)
                                      'precio_con_igv': errPrecio,
                                  };
                                  errorGeneral = null;
                                  guardando = errores.isEmpty;
                                });
                                if (!guardando) return;
                                try {
                                  await _guardar(
                                    ctx,
                                    repo,
                                    original,
                                    id,
                                    nombre,
                                    codigo,
                                    precio,
                                    tipo,
                                  );
                                } catch (error) {
                                  if (!ctx.mounted) return;
                                  setModal(() {
                                    guardando = false;
                                    errores = error is ErrorApi
                                        ? error.campos
                                        : const {};
                                    errorGeneral = error is ErrorApi
                                        ? error.mensajeGeneral({
                                            'nombre',
                                            'codigo',
                                            'precio_con_igv',
                                          })
                                        : 'No se pudo guardar. Inténtalo de nuevo.';
                                  });
                                }
                              },
                        child: const Text('Guardar'),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _guardar(
    BuildContext ctx,
    Repositorio repo,
    Producto? original,
    String id,
    TextEditingController nombre,
    TextEditingController codigo,
    TextEditingController precio,
    TipoPrecio tipo,
  ) async {
    final valor = Decimal.parse(precio.text.replaceAll(',', '.'));
    final ahora = DateTime.now().toUtc();
    await repo.guardarProducto(
      productoConCambiosDelFormulario(
        original: original,
        id: id,
        codigo: codigo.text.trim().isEmpty ? null : codigo.text.trim(),
        nombre: nombre.text.trim(),
        tipoPrecio: tipo,
        precioConIgv: valor,
        ahora: ahora,
      ),
    );
    // Si ya tocó Cancelar, la hoja se está cerrando: otro pop sacaría la página.
    if (ctx.mounted && ModalRoute.of(ctx)!.isCurrent) Navigator.pop(ctx);
    if (mounted) setState(() {});
  }
}
