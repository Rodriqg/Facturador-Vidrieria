import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/modelos.dart';
import '../../core/repositorio.dart';

/// Avisa qué ventas de este teléfono el servidor no registró y por qué. Se
/// actualiza solo: un rechazo puede ocurrir de fondo, con la pantalla abierta.
class AvisoVentasNoRegistradas extends ConsumerWidget {
  const AvisoVentasNoRegistradas({super.key, this.maximo, this.onTap});

  /// Cuántas detallar, de la más nueva a la más vieja; null = todas.
  final int? maximo;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final ventas = ref.watch(ventasNoRegistradasProvider).value ?? const [];
    final visibles = ventas.take(maximo ?? ventas.length).toList();
    final ocultas = ventas.length - visibles.length;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final venta in visibles)
          Card(
            color: Theme.of(context).colorScheme.errorContainer,
            child: InkWell(
              onTap: onTap,
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: DetalleVentaNoRegistrada(venta),
              ),
            ),
          ),
        if (ocultas > 0)
          TextButton(
            onPressed: onTap,
            child: Text('Y $ocultas más sin registrar. Ver en Ventas'),
          ),
      ],
    );
  }
}

/// Cuál venta es (cliente, total, ítems, fecha) y qué contestó el servidor.
class DetalleVentaNoRegistrada extends StatelessWidget {
  const DetalleVentaNoRegistrada(this.venta, {super.key});
  final VentaNoRegistrada venta;

  @override
  Widget build(BuildContext context) {
    final fecha = venta.creadaEn?.toLocal();
    String dos(int n) => n.toString().padLeft(2, '0');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(venta.titulo, style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: 4),
        Text(
          '${venta.tipo.nombre} · ${venta.cliente ?? 'Cliente sin identificar'}'
          ' · S/ ${venta.total.toStringAsFixed(2)}',
        ),
        if (venta.items.isNotEmpty) Text(venta.items.join(', ')),
        if (fecha != null)
          Text(
            'Cargada el ${dos(fecha.day)}/${dos(fecha.month)}/${fecha.year} '
            '${dos(fecha.hour)}:${dos(fecha.minute)}',
          ),
        const SizedBox(height: 4),
        Text('Motivo: ${venta.motivo}'),
      ],
    );
  }
}
