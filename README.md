# Facturador para Vidriería

> **Estado: en desarrollo.** Este repositorio contiene una aplicación Android y un
> backend para gestionar clientes, productos, ventas y comprobantes electrónicos de
> una vidriería familiar en Perú. No se debe considerar listo para producción: la
> comunicación de baja está pendiente y aún falta completar la validación operativa
> antes de emitir comprobantes reales.

El proyecto usa Flutter para la aplicación móvil, Spring Boot para la API y
PostgreSQL para los datos. La integración de emisión está preparada para SUNAT y se
ha probado contra su entorno beta. La especificación compartida de datos y API está
en [`contrato/`](./contrato).

## Estado actual

- La app incluye inicio de sesión, gestión de clientes y productos, ventas y
  cotizaciones, operación sin conexión con sincronización posterior, consulta de
  comprobantes, PDF y notas de crédito.
- El backend implementa API autenticada, persistencia con Flyway, cálculo y
  numeración de ventas, generación de PDF y flujo de emisión.
- La emisión a SUNAT se ha ejercitado contra el entorno beta. Esto no equivale a
  una habilitación para producción.
- Siguen pendientes, entre otros trabajos, completar la comunicación de baja,
  terminar elementos de interfaz como el dashboard y realizar la validación
  controlada de producción y operación.

Consulta [`docs/estado.md`](./docs/estado.md) y
[`docs/entregables.md`](./docs/entregables.md) para el seguimiento y el detalle de
los entregables. El contrato en `contrato/modelo-datos.md` y `contrato/openapi.yaml`
es la fuente de verdad para reglas y API.

## Estructura

| Ruta | Contenido |
|---|---|
| [`app/`](./app) | Aplicación Flutter (Android y Windows) |
| [`backend/`](./backend) | API Spring Boot, PostgreSQL, migraciones y pruebas |
| [`contrato/`](./contrato) | Modelo de datos, reglas de negocio y OpenAPI |
| [`despliegue/`](./despliegue) | Docker Compose, Caddy y plantilla de configuración de despliegue |
| [`docs/`](./docs) | Estado, guías, entregables e investigación |
| [`Arquitectura/`](./Arquitectura) | Material de arquitectura |

## Requisitos

- Java 21
- Flutter SDK compatible con el proyecto
- Docker Desktop para PostgreSQL y pruebas de integración del backend

## Ejecución local

### Backend

Desde PowerShell:

```powershell
cd backend
docker compose up -d
.\mvnw.cmd spring-boot:run
```

La API queda disponible por defecto en `http://localhost:8080/api/v1`. La
configuración se lee de variables de entorno; `.env` no se carga automáticamente
por Spring Boot. Consulta `backend/README.md` y `docs/prueba-local.md` para la
configuración completa.

### Aplicación

En otra terminal, desde la raíz del repositorio:

```powershell
cd app
flutter pub get
flutter run --dart-define=API_URL=http://10.0.2.2:8080/api/v1
```

La dirección `10.0.2.2` permite que el emulador Android alcance el `localhost` de
la computadora. Para ejecutar en un teléfono físico, configura `API_URL` con una
dirección del backend alcanzable desde ese dispositivo. La guía
[`docs/prueba-local.md`](./docs/prueba-local.md) describe ese caso.

## Verificaciones

```powershell
# Backend
cd backend
.\mvnw.cmd verify

# App
cd ..\app
flutter analyze
flutter test
```

Las pruebas de integración del backend usan Testcontainers; Docker debe estar
activo. Revisa el resumen de Maven y los tests omitidos al interpretar el resultado.
Las pruebas que envían comprobantes al beta de SUNAT son explícitas y están fuera
de la verificación normal. Consulta las instrucciones en `docs/entregables.md` antes
de ejecutarlas.

## Configuración y datos sensibles

No guardes contraseñas, claves JWT, credenciales SOL, certificados privados ni
datos reales del emisor en Git. Usa los archivos `.env.example` como plantillas y
mantén los valores reales en archivos locales ignorados o en el entorno de
despliegue.

## Documentación

- [Estado y pendientes](./docs/estado.md)
- [Guía de prueba local](./docs/prueba-local.md)
- [Guía de despliegue](./docs/despliegue.md)
- [Entregables y criterios](./docs/entregables.md)
- [Contrato de datos](./contrato/modelo-datos.md)
- [Contrato de API](./contrato/openapi.yaml)
