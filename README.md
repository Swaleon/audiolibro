# Audiolibro

App Android para convertir documentos **PDF, Word (.docx) y TXT** en audio con voces neuronales en español
que funcionan **sin conexión** y sin coste.

**[Descargar el APK](../../releases/latest)**

<p align="center">
  <img src="docs/screenshots/1-documento.png" alt="Elegir un PDF, Word o TXT" width="240">
  <img src="docs/screenshots/2-voces.png" alt="Documento cargado con páginas y capítulos, y selección de voz" width="240">
  <img src="docs/screenshots/3-generar.png" alt="Velocidad de lectura, formato M4A o WAV y duración estimada antes de generar" width="240">
</p>

## Qué hace

- Lee PDF (con texto), DOCX y TXT.
- **Elegir qué leer sobre el propio documento**: todo, un rango de páginas, capítulos concretos o un fragmento.
  En PDF se ve el documento real y se marca «empezar aquí / terminar aquí»; en Word y TXT se ve el texto por
  párrafos. Incluye lista de capítulos (marcadores del PDF, estilos «Título 1» de Word, líneas «Capítulo X») y
  una estimación de lo que durará el audio.
- Limpia el texto antes de leerlo: quita cabeceras/pies y números de página, une palabras cortadas, expande
  abreviaturas.
- **Voces** (todas funcionan sin conexión una vez preparadas):
  - **Piper**, las más naturales y con la mejor pronunciación (usan espeak-ng para leer cada palabra):
    **Daniela** (mujer, acento argentino/rioplatense), **Claude** (mujer, México), **Miro** (hombre, España) y
    **Ald** (hombre, México). Se **descargan dentro de la app** la primera vez que se eligen (63-114 MB, mejor
    con wifi) y quedan guardadas; así el APK no crece.
  - **Supertonic 3** (acento de España), incluidas en el APK: Mujer 1, Mujer 3, Hombre 1, Hombre 3 y Hombre 4.
  - La app recuerda la última voz, velocidad y formato elegidos.
- **Formato de salida**: MP4/M4A directo (AAC, unas 10 veces más ligero) o WAV. El M4A se codifica al terminar
  sin pasar por un WAV gigante; si la codificación fallara, se entrega en WAV y no se pierde el trabajo.
- **Velocidad de generación**: modo «Rápida» (3 pasos de síntesis) o «Máxima» (5), y varios procesos en paralelo
  según los núcleos del móvil (dos con 8 núcleos o más).
- **Limpieza del audio** al terminar: filtro de graves y agudos, puerta suave contra el siseo en las pausas,
  normalización de volumen y reducción de 44,1 a 22,05 kHz. Es streaming: funciona con libros de horas.
- **Generación en segundo plano**: corre en un servicio en primer plano con notificación de progreso (y botón
  «Cancelar»); puedes usar otras apps o bloquear el móvil. Avisa al terminar o si falla.
- **Reanudación**: el progreso se guarda en disco; si Android detiene el servicio con la app abierta se relanza
  solo, y si ocurre con la app cerrada avisa y, al abrirla, puedes continuar desde el último fragmento. Tras un
  error, «Reintentar» continúa sin perder lo generado.
- **Reproductor**: reanuda donde lo dejaste, saltos de 15 s, velocidad, **mini barra** en la app y controles
  fuera de ella (pantalla de bloqueo, desplegable de notificaciones y botones de los auriculares).
- Guardar en *Descargas/Audiolibro*, compartir y convertir WAV → M4A desde «Mis audios».

## Limitaciones conocidas

- Los PDF escaneados (solo imágenes) no se pueden leer: haría falta OCR.
- Algunos fabricantes (Xiaomi, Samsung…) cierran apps en segundo plano de forma agresiva; la app pide una vez
  excluirla del ahorro de batería para evitarlo.
- El APK está firmado con la clave de depuración: es válido para instalar, no para Google Play.
- No se ha probado en un dispositivo real durante el desarrollo (solo análisis estático y pruebas de la lógica
  en el PC), así que conviene informar de cualquier fallo.

## Compilar

Requiere Flutter (estable) y el SDK de Android.

```
flutter pub get
flutter build apk --release --split-per-abi
```

En Windows, **la ruta del proyecto, del SDK de Android y de la caché de Pub/Gradle no deben contener
caracteres no ASCII** (por ejemplo `É`), o Gradle y el compilador de Dart fallan.

## Notas técnicas

- Síntesis: `sherpa_onnx` **fijado en 1.13.8**: la 2.x eliminó espeak-ng, que necesitan las voces Piper. No
  actualizar sin comprobarlo.
- Voces Piper: modelos fp32 de `huggingface.co/csukuangfj/vits-piper-*` (modelo + `tokens.txt`); los datos de
  pronunciación (`assets/voices/espeak-ng-data.zip`, 9 MB) van en el APK y se descomprimen al primer uso. Por eso la
  app tiene permiso de **Internet** (solo se usa para descargar voces). Los datos de
  [espeak-ng](https://github.com/espeak-ng/espeak-ng) se distribuyen bajo **GPL-3.0**; cada voz Piper tiene la
  licencia de su ficha de modelo. Detalle en [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
- Voces: [Supertonic 3](https://huggingface.co/Supertone/supertonic-3) en su paquete int8 de sherpa-onnx
  (`assets/voices/supertonic3`). Código bajo licencia MIT; el modelo bajo **OpenRAIL-M** (uso permitido con las
  restricciones de uso dañino de esa licencia; ver `assets/voices/supertonic3/LICENSE` y la página del modelo).
- Un único `AudioPlayer` compartido (`AppPlayer`): `just_audio_background` solo admite una instancia.
- **No usar `shared_preferences`**: en Android guarda su instancia en un registro nativo global del proceso que se
  vacía al destruirse cualquier motor de Flutter. El servicio de generación crea y destruye el suyo, así que
  después de generar fallaba con «No instance with no name has been registered». Los ajustes van en un JSON
  propio (`LocalPrefs`).
- Plugin local `packages/audiolibro_native` (Java): codificador AAC con `MediaCodec` y guardado en Descargas.
  Es un plugin y no código en `MainActivity` para que también esté en el motor del servicio en segundo plano.
- PDF: `pdfrx` (también el visor). DOCX: `archive` + `xml`.
- Iconos y su fuente editable en `design/` (el patito con cascos es un SVG).
