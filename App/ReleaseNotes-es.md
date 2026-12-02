# Release notes

## [Unreleased]

## [0.6.1] - 2026-12-02

### Captura y grabación de ventanas Liquid Glass

- **Refracción Liquid Glass real en capturas y grabaciones de ventanas.** Se corrigió el problema en macOS 27 por el que las ventanas Liquid Glass translúcidas (como WallpaperMachine en modo Liquid Glass al 100 %) se capturaban en gris opaco plano. Las ventanas visibles en una sola pantalla ahora se capturan mediante una lista permitida limitada al fondo de pantalla por debajo de los iconos del escritorio, conservando esquinas redondeadas y sombras nativas en las capturas mientras excluye iconos, widgets, barra de menús, ventanas secundarias, aplicaciones subyacentes y ventanas abiertas posteriormente.
- **Seguimiento y ciclo de vida de grabación más estables.** Las grabaciones de ventana siguen movimientos y cambios de tamaño mediante límites de Quartz sin agotar ScreenCaptureKit, continúan grabando durante arrastres y al minimizar la ventana (restaurando la refracción del fondo al detenerse o restaurarla), conservan el último fotograma estático confirmado tras reconfigurar el flujo y finalizan el vídeo correctamente si la ventana se cierra o la reconfiguración falla repetidamente.

### Desbordamiento en Acceso rápido y mejoras en Guías

- **Selector de desbordamiento al pasar el cursor en Acceso rápido.** Pasar el cursor sobre la insignia `+N` en Acceso rápido ahora despliega un selector para inspeccionar, usar o restaurar capturas más allá de las cinco tarjetas visibles, manteniendo el orden cronológico, las cuentas atrás y retenciones, el ciclo de vida de Vista rápida y la restauración del foco de teclado tras enviar tarjetas a la Papelera.
- **Correcciones del panel emergente y la interacción de Guías y diseño.** El panel de ajustes ahora permanece dentro de los límites de la pantalla y se redimensiona correctamente mientras está abierto, las barras de herramientas aparecen en la pantalla correcta, se coordina la entrada entre Guías y Dibujo en pantalla, se restaura la interacción al salir del modo clic a través, la edición de texto en línea comienza vacía y se evitan solicitudes innecesarias de permiso de captura al dibujar.

## [0.6.0] - 2026-12-01

### Guías y cuadrícula, atajos personalizados ilimitados y Todo en uno más preciso

- **Superposición en vivo de Guías y diseño.** Coloca guías horizontales, verticales y en cruz con cuadrículas de diseño sobre cualquier pantalla, con ajuste a la cuadrícula, lecturas de posición y espaciado en `pt`/`px`, modo clic a través (`T`) e integración con Atajos, esquema URL (`screen-guides`) y Raycast.
- **Atajos de captura personalizados sin límite.** Crea tantos preajustes como necesites en Ajustes › Atajos: heredan los valores globales y permiten personalizar el modo de captura, las acciones posteriores, el puntero, la congelación de pantalla, la geometría de selección (libre, proporción o píxeles fijos), la lupa y el formato o calidad de salida, además de lanzarlos por URL o Raycast.
- **Instantáneas nativas de ventanas y selección sensible a transparencia en Todo en uno.** Todo en uno distingue automáticamente entre arrastrar un área o hacer clic en una ventana, precarga instantáneas nativas con vistas previas compuestas, aplica detección de impacto con canal alfa para ventanas con forma y menús emergentes, y mejora la recuperación tras pantalla completa y Vista rápida del Finder.

### Ocultación temporal en Studio y OCR mucho más rápido

- **Máscaras de ocultación temporal en Studio.** Cubre zonas sensibles durante intervalos concretos en la línea de tiempo de Studio, junto con el control de visibilidad del cursor y mayor protección de privacidad al grabar.
- **Modo de escritura a mano VLM acotado y herramientas de fórmulas/MathML.** Reconoce texto manuscrito con el modo VLM acotado, copia fórmulas en MathML desde el panel OCR y ejecuta Capturar fórmula desde Raycast o Atajos.
- **Procesos OCR en caliente para lecturas consecutivas al instante.** Los procesos auxiliares del lector de texto permanecen preparados en un grupo en reposo acotado (con aislamiento estricto de VLM y liberación automática ante presión de memoria, reposo del sistema o cambios de paquetes) en lugar de recargar modelos Core ML/MLX en cada captura; Capturar fórmula precalienta al arrastrar, Vision evita precalentamientos redundantes y las sesiones de traducción se mantienen brevemente entre traducciones seguidas.

### Refuerzo integral y mayor fiabilidad

- **Auditoría completa de subsistemas y arrastre sin duplicados.** Se endurecieron la nube y el compartido, el renderizado atómico de anotaciones, la unión de desplazamiento, la selección de ventanas, Acceso rápido, Historial, Fijados, Ajustes, la barra de menús y la extensión Compartir, además de preparar en segundo plano las entregas de grabaciones e imágenes sin cambios para evitar copias duplicadas al arrastrar.

## [0.5.1] - 2026-11-28

### Seguridad reforzada y edición más segura

- **Mayor seguridad en ShareX, paquetes Studio y ajustes en la nube.** Se bloqueó la expansión de entidades externas XML (XXE) y los índices negativos en plantillas ShareX, se rechazan enlaces simbólicos y nombres reservados en paquetes `.omsstudio`, se validan las regiones de Amazon S3 y endpoints personalizados y WebDAV exige explícitamente contraseña.
- **Cierre, borrado y reinicio protegidos.** El editor de anotaciones aplica automáticamente borradores pendientes de texto y recorte antes de copiar, guardar o cerrar; descartar una grabación activa pide confirmación; y el reinicio espera a que se apruebe el cierre para evitar abrir dos copias si se cancela el guardado.

### Anotación, grabación y Studio más pulidos

- **Atajos de copia más claros y correcciones de renderizado.** `⌘C` en el editor copia siempre la captura final, mientras que `⌥⌘C` («Copiar marcas») copia las marcas seleccionadas entre ventanas. Se corrigió el atenuado de Foco sobre ocultaciones borrosas o pixeladas, el cuentagotas en píxeles semitransparentes, la protección frente a doble clic tras marcas opacas y el límite de tamaño de imagen.
- **Captura, grabación y Studio más estables.** Se corrigieron el cambio de ventana entre varias pantallas, la restauración de iconos del escritorio, la cancelación de Repetición al iniciarse, el orden de pausa de la cámara, el límite de 50 fps en GIF con bloqueo ante exportaciones simultáneas, la barra compacta de Studio y la protección frente a cortes que dejan el vídeo vacío.

### Mejoras en OCR, Historial, Fijados, exportación y actualizaciones

- **OCR más preciso y varias imágenes desde Compartir.** El formateo de fórmulas ya no altera precios en texto (como `$5 to $10`), las tablas Markdown/HTML eliminan retornos de carro, las líneas de altura cero no rompen la traducción y compartir varias imágenes a Reconocer texto abre ventanas OCR en cascada sin sobrescribir las anteriores.
- **Historial, Acceso rápido, Fijados, exportación y actualizaciones.** Se añadió una pila LIFO para deshacer varios envíos individuales a la Papelera y ajuste automático de selección al filtrar; se corrigieron saltos de tarjetas en las esquinas superiores y la sincronización de Vista rápida, el zoom en notas fijadas cortas y la caché obsoleta al arrastrar fijados rotados; se aplicó la orientación EXIF en exportaciones/PDF/collages/miniaturas, se conservó el DPI Retina en TIFF del portapapeles, se priorizó Display P3 en color amplio, se unificó la tecla global `Esc` y se corrigieron las comprobaciones en segundo plano de Sparkle.

## [0.5.0] - 2026-11-25

### Captura, grabación y edición en Studio más ágiles

- **Desplazamiento en 4 direcciones y temporizador flexible.** Captura con desplazamiento hacia abajo, arriba, izquierda o derecha con velocidad ajustable; cambia los segundos del temporizador en pantalla (`D` o `1`–`5`) y cancélalo con `Esc` o un clic.
- **Control de audio previo y durante la grabación.** Comprueba el nivel del micrófono en vivo antes de grabar, siléncialo o actívalo durante la grabación, pausa o activa Dibujar en pantalla desde la barra de menús y elige la frecuencia y el tamaño desde el menú emergente Crear GIF.
- **Forma de onda, volumen general, recorte y paquetes de Studio.** Visualiza la forma de onda del audio en la línea de tiempo, ajusta el volumen general con fundidos de entrada/salida y microfundidos en los cortes, recorta el vídeo de forma no destructiva, arrastra o redimensiona tramos de velocidad y cortes, controla la reproducción con `J`/`K`/`L`, haz zoom con pellizco en la línea de tiempo y exporta o importa paquetes independientes `.omsstudio`.

### Anotación, OCR y traducción mejorados

- **Flujo de marcado más rápido.** Haz doble clic en una herramienta para bloquearla, mantén Ocultar activo tras cada trazo, copia y pega marcas entre editores, toma colores del lienzo compuesto, elige entre Copiar y cerrar o Copiar sin cerrar (`⌘C`), ajusta el radio de esquinas y la intensidad de ocultación, y ejecuta Reconocer texto o Imprimir desde el editor.
- **Panel OCR ampliable, edición de tablas y cambio rápido de idioma.** Amplía y desplaza imágenes en el panel OCR, edita celdas de tablas y exporta en CSV o TSV (RFC-4180), configura delimitadores LaTeX para fórmulas, cambia el idioma de destino directamente en la lupa de traducción y copia, guarda o fija la imagen traducida.
- **Idiomas de OCR y espejos de modelos.** Configura idiomas preferidos de reconocimiento, activa o desactiva paquetes de modelos individualmente y añade un espejo de descarga personalizado en Ajustes.

### Historial, fijados, Acceso rápido y automatización

- **Más control en Historial, Fijados y Acceso rápido.** Selección múltiple con `⇧+Flecha`, filtros por fecha y app, uso de disco, deshacer Papelera durante 5 segundos y collages de varias columnas reordenables; tarjetas de Acceso rápido en las cuatro esquinas con cierre automático opcional; restauración de hasta 5 elementos fijados cerrados con sus transformaciones.
- **Más acciones en Atajos, esquema URL, Raycast y Compartir.** Nuevas acciones para anotar área, traducir área, selector de color, medir, dibujar en pantalla, guardar repetición y subir imagen (devolviendo la URL), junto con comandos de Raycast, Reconocer texto en el menú Compartir, cuatro nuevos atajos globales y gestión de apps bloqueadas.
- **Correcciones de código y fiabilidad.** Mejor eliminación de números de línea junto a márgenes estrechos y conservación de `//` en comentarios CJK, metadatos DPI Retina en PNG y limpieza conjunta de paquetes `.studio` al mover grabaciones a la Papelera.

## [0.4.0] - 2026-11-22

### Más formas de editar en Studio

- **Controla el ritmo y el sonido.** Cambia la velocidad de un tramo entre 0,5× y 4×, ajusta por separado el sonido del sistema y el micrófono, y dirige el zoom a un punto fijo en vez de seguir al puntero.
- **Cambia el fondo.** Desenfoca o quita el fondo de la cámara y coloca la grabación sobre una imagen o una copia desenfocada de sí misma. La exportación conserva el aspecto de la vista previa.
- **Exporta GIF y abre MP4 y MOV.** Exporta como GIF un proyecto editado en Studio, o abre un MP4 o MOV en la ventana de grabación para recortarlo o crear un GIF.

### Captura, anota y comparte

- **Lupa y Borrado.** Amplía un detalle hasta 4× o cubre una zona con los colores que la rodean. Los proyectos con estas marcas requieren OhMyShot 0.4.0 o posterior.
- **Fija y comparte sin salir.** Fija o sube una captura desde Anotar área; desde el editor también puedes compartirla. Las imágenes fijadas se pueden recuperar al volver a abrir la app.
- **Aprovecha el Historial de capturas.** Conserva los favoritos más allá del plazo habitual, arrastra o comparte varias capturas a la vez y copia texto desde el historial o Acceso rápido sin abrir el panel de reconocimiento.
- **Consulta las teclas al momento.** Pulsa ? al elegir un área o una ventana para ver sus teclas. En una pantalla congelada, pulsa B para ajustar el marco a su contenido.

### Ocultaciones y guardados más fiables

- **Lo que ocultas sigue oculto.** El desenfoque y el pixelado superpuestos usan las ocultaciones ya dibujadas, y los fondos desenfocados se crean con la captura ya ocultada. El editor, las exportaciones y las capturas compartidas respetan el mismo orden.
- **Conserva tu trabajo si falla el guardado.** Las anotaciones hechas en el área se pueden abrir en el editor aunque no se guarden en el historial. Los clips de repetición se conservan aunque no se puedan añadir al historial.

## [0.3.0] - 2026-11-21

### Todo en uno: elige una ventana y mide al momento

- **Haz clic en una ventana para capturarla.** Todo en uno resalta la ventana bajo el puntero y un clic la enmarca para cualquier tipo de captura. Arrastrar sigue eligiendo un área libre.
- **Mide desde la barra.** Pulsa M para medir sobre la pantalla congelada sin empezar de nuevo.
- **Un comienzo limpio.** Todo en uno se abre sin nada seleccionado, y L recupera la última área.

### Capturas con mejor acabado

- **Esquinas redondeadas y una sombra suave**, como iShot da a cada captura. Actívalas en Ajustes › Capturas de pantalla › Fondo.

### Texto leído tal como se ve

- **Las filas no se separan.** Capturar texto lee un listado de terminal, una lista de ajustes o una fila de una tabla como una sola línea, y reconoce las llaves en el código.
- **Pantallas ultrapanorámicas sin errores.** Una pantalla ultrapanorámica muy densa ya no pierde ni repite líneas.

### Tu trabajo, a salvo

- **Nada se pierde si algo falla.** Una captura que no se puede mover a la Papelera se queda en el Historial de capturas, al reemplazar una grabación se conserva la anterior hasta que la nueva está lista, y el editor sigue abierto hasta que se guardan los cambios.
- **Grabaciones que se detienen limpiamente.** Si el disco se llena o el archivo deja de poder escribirse, la grabación se detiene al instante e indica hasta qué momento se ha conservado. Studio conserva el borrador de una grabación hasta que todo esté guardado.
- **Ocultaciones más fuertes.** Desenfoque y Pixelado son más intensos en áreas grandes.

### Datos de uso

- **Datos de uso ahora está activado de forma predeterminada.** Solo envía los recuentos diarios de capturas de pantalla, grabaciones y reconocimientos de texto, con las versiones de la app y de macOS y un ID aleatorio que cambia cada día; nunca capturas, texto reconocido ni nombres de archivo. Desactívalo en Ajustes › General › Datos de uso, lo que también elimina los recuentos no enviados.

## [0.2.0] - 2026-11-19

### Siempre al día

- **Actualizaciones desde nuestra web.** La información de actualización y los archivos se descargan desde la web de OhMyShot, con GitHub como alternativa.
- **Avisos más visibles.** La nueva versión permanece al principio del menú y aparece una flecha junto al icono de la barra de menús. Puedes actualizar ahora o pedir un recordatorio para mañana.

### Una nueva ventana de novedades

- La ventana de **Novedades** se abre después de actualizar. Puedes leerla sin conexión.
- Las notas admiten títulos, listas, enlaces, énfasis y código en Markdown, además de un banner personalizado.

### Tú decides cuándo actualizar

- Se buscan actualizaciones al iniciar la app y cada seis horas. Las descargas y los reinicios siguen requiriendo tu confirmación.
