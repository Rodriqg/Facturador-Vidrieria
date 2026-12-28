import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';
import '../../core/modelos.dart';
import '../../core/repositorio.dart';
import '../../core/repositorio_http.dart' show ErrorApi;
import '../../core/validacion_documento.dart';

Cliente clienteConCambiosDelFormulario({
  required Cliente? original,
  required String id,
  required TipoDocumento tipoDocumento,
  required String? numeroDocumento,
  required String nombre,
  required String? direccion,
  required String? telefono,
  required bool frecuente,
  required DateTime ahora,
}) => Cliente(
  id: id,
  tipoDocumento: tipoDocumento,
  numeroDocumento: numeroDocumento,
  nombre: nombre,
  direccion: direccion,
  telefono: telefono,
  correo: original?.correo,
  frecuente: frecuente,
  activo: original?.activo ?? true,
  creadoEn: original?.creadoEn ?? ahora,
  actualizadoEn: ahora,
);

class ClientesPage extends ConsumerStatefulWidget {
  const ClientesPage({super.key});
  @override
  ConsumerState<ClientesPage> createState() => _ClientesPageState();
}

class _ClientesPageState extends ConsumerState<ClientesPage> {
  final search = TextEditingController();

  @override
  Widget build(BuildContext context) {
    final repo = ref.watch(repositorioProvider);
    return Scaffold(
      appBar: AppBar(title: const Text('Clientes')),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => _editar(),
        icon: const Icon(Icons.person_add),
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
                labelText: 'Buscar por nombre o documento',
                border: OutlineInputBorder(),
              ),
            ),
          ),
          Expanded(
            child: ListView(
              children: [
                for (final c in repo.buscarClientes(search.text))
                  ListTile(
                    title: Text(c.nombre),
                    subtitle: Text(
                      '${c.tipoDocumento.name} · ${c.numeroDocumento ?? 'Sin documento'}',
                    ),
                    trailing: const Icon(Icons.edit),
                    onTap: () => _editar(c),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _editar([Cliente? original]) async {
    final nombre = TextEditingController(text: original?.nombre);
    final documento = TextEditingController(
      text: original?.numeroDocumento ?? '',
    );
    final direccion = TextEditingController(text: original?.direccion ?? '');
    final telefono = TextEditingController(text: original?.telefono ?? '');
    var tipo = original?.tipoDocumento ?? TipoDocumento.DNI;
    var frecuente = original?.frecuente ?? false;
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
                  original == null ? 'Nuevo cliente' : 'Editar cliente',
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
                              DropdownButtonFormField<TipoDocumento>(
                                initialValue: tipo,
                                isExpanded: true,
                                decoration: const InputDecoration(
                                  labelText: 'Tipo de documento',
                                ),
                                items: TipoDocumento.values
                                    .map(
                                      (t) => DropdownMenuItem(
                                        value: t,
                                        child: Text(t.name),
                                      ),
                                    )
                                    .toList(),
                                onChanged: (v) => setModal(() => tipo = v!),
                              ),
                              if (tipo != TipoDocumento.SIN_DOCUMENTO)
                                TextField(
                                  controller: documento,
                                  keyboardType: TextInputType.number,
                                  decoration: InputDecoration(
                                    labelText: 'Número de documento',
                                    errorText: errores['numero_documento'],
                                  ),
                                ),
                              TextField(
                                controller: nombre,
                                decoration: InputDecoration(
                                  labelText: 'Nombre o razón social',
                                  errorText: errores['nombre'],
                                ),
                              ),
                              TextField(
                                controller: direccion,
                                decoration: InputDecoration(
                                  labelText: 'Dirección (opcional)',
                                  errorText: errores['direccion'],
                                ),
                              ),
                              TextField(
                                controller: telefono,
                                keyboardType: TextInputType.phone,
                                decoration: InputDecoration(
                                  labelText: 'Teléfono (opcional)',
                                  errorText: errores['telefono'],
                                ),
                              ),
                              CheckboxListTile(
                                value: frecuente,
                                onChanged: (v) =>
                                    setModal(() => frecuente = v ?? false),
                                title: const Text('Cliente frecuente'),
                                contentPadding: EdgeInsets.zero,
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
                                final errDoc = validarDocumento(
                                  tipo,
                                  documento.text,
                                );
                                final errNom = nombre.text.trim().isEmpty
                                    ? 'Escribe el nombre del cliente.'
                                    : null;
                                setModal(() {
                                  errores = {
                                    if (errDoc != null)
                                      'numero_documento': errDoc,
                                    if (errNom != null) 'nombre': errNom,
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
                                    tipo,
                                    frecuente,
                                    nombre,
                                    documento,
                                    direccion,
                                    telefono,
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
                                            if (tipo !=
                                                TipoDocumento.SIN_DOCUMENTO)
                                              'numero_documento',
                                            'nombre',
                                            'direccion',
                                            'telefono',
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
    Cliente? original,
    String id,
    TipoDocumento tipo,
    bool frecuente,
    TextEditingController nombre,
    TextEditingController documento,
    TextEditingController direccion,
    TextEditingController telefono,
  ) async {
    final ahora = DateTime.now().toUtc();
    await repo.guardarCliente(
      clienteConCambiosDelFormulario(
        original: original,
        id: id,
        tipoDocumento: tipo,
        numeroDocumento: tipo == TipoDocumento.SIN_DOCUMENTO
            ? null
            : documento.text.trim(),
        nombre: nombre.text.trim(),
        direccion: direccion.text.trim().isEmpty ? null : direccion.text.trim(),
        telefono: telefono.text.trim().isEmpty ? null : telefono.text.trim(),
        frecuente: frecuente,
        ahora: ahora,
      ),
    );
    // Si ya tocó Cancelar, la hoja se está cerrando: otro pop sacaría la página.
    if (ctx.mounted && ModalRoute.of(ctx)!.isCurrent) Navigator.pop(ctx);
    if (mounted) setState(() {});
  }
}
