# Licencias de terceros

El código de este repositorio está bajo licencia [MIT](LICENSE). La app usa y distribuye componentes de terceros con
sus propias licencias:

| Componente | Uso | Licencia |
|---|---|---|
| [sherpa-onnx](https://github.com/k2-fsa/sherpa-onnx) | Motor de síntesis de voz | Apache-2.0 |
| [espeak-ng](https://github.com/espeak-ng/espeak-ng) | Pronunciación para las voces Piper (`assets/voices/espeak-ng-data.zip` y biblioteca nativa incluida en sherpa-onnx) | GPL-3.0-or-later |
| [Supertonic 3](https://huggingface.co/Supertone/supertonic-3) | Voces incluidas en el APK (`assets/voices/supertonic3`) | Código MIT; modelo OpenRAIL-M (ver `assets/voices/supertonic3/LICENSE`) |
| Voces [Piper](https://github.com/rhasspy/piper) | Se descargan desde Hugging Face al elegirlas; no están en este repositorio | La de la ficha de cada modelo |

## Nota sobre la GPL

El APK incluye espeak-ng, que se distribuye bajo GPL-3.0. Por eso el APK compilado, como obra conjunta, se rige por
los términos de la GPL-3.0; el código propio de este repositorio sigue siendo MIT, que es compatible con ella. El
código fuente de espeak-ng está en <https://github.com/espeak-ng/espeak-ng> y el de esta app, en este repositorio.
