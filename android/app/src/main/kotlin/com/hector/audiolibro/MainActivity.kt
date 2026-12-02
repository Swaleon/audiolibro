package com.hector.audiolibro

import com.ryanheise.audioservice.AudioServiceActivity

/**
 * Las herramientas nativas (codificar a M4A, guardar en Descargas) viven en el plugin
 * `audiolibro_native`, para que también estén disponibles en el motor del servicio en segundo plano.
 */
class MainActivity : AudioServiceActivity()
