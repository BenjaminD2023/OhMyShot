# Release notes

## [0.11.0]

- Atajos de captura personalizados y censura de vídeo con intervalos en Studio.
- Selección de ventanas mejorada con instantáneas y detección de áreas transparentes.
- OCR reutiliza procesos ligeros; libera modelos pesados tras responder y descarta procesos fallidos.
- Conserva las funciones y preferencias del fork.

## [0.9.0]

### Novedades

- Dibuja en la pantalla con un puntero láser que se desvanece, paso de clics, Deshacer y Borrar.
- Detecta códigos QR y de barras en selecciones congeladas y Quick Access; copia su contenido o abre su página web.
- Añade marcas de agua, bocadillos y contadores con puntero. Cambia el tamaño de varias anotaciones juntas y gíralas.
- Combina capturas del historial en un collage o expórtalas a un PDF de varias páginas.

### Mejoras

- Mejora la distribución de traducciones, las listas, la selección de partes de ventanas y el ajuste de bordes.
- Corrige la sustitución de la ventana de collage. Se conservan las funciones del fork y las preferencias guardadas.

## [0.8.0]

### Novedades

- El lienzo del editor crece para incluir anotaciones fuera del borde y se reduce cuando vuelven. El área añadida usa un color del borde.
- El bloqueo del lienzo y la anotación sobre la pantalla mantienen límites fijos.

### Correcciones

- La copia del editor y las acciones de Quick Access cierran la ventana o tarjeta solo al completarse correctamente. Si fallan o se cancelan, conservan el contenido.
- Se mantienen las ediciones de texto y recorte de la vista previa y las preferencias del fork.

## [0.7.0]

### Novedades

- Un clic en el icono de la barra de menús abre un lanzador con mosaicos para capturas, grabaciones, reconocimiento de texto y herramientas.
- Pulsa el atajo de un mosaico para abrir su ajuste. El clic derecho mantiene el menú tradicional.

### Mejoras

- Se ha refinado la distribución del selector de ventanas.
- El lanzador conserva los comandos y las preferencias de actualización del fork.

## [0.6.0]

### Novedades

- Previsualiza ventanas de aplicaciones en cualquier pantalla o Space antes de capturar o grabar.
- Una guía de cuatro pasos explica permisos, atajos y la primera captura. Puede volver a abrirse desde el menú y los ajustes.
- Consulta las notas sin conexión y las actualizaciones en la barra de menús, con recordatorio para mañana.

### Mejoras

- Escape cancela la lectura de texto, fórmulas y la traducción mientras la selección permanece resaltada.
- El primer reconocimiento OCR puede esperar 60 segundos e intenta preparar los modelos Vision en segundo plano. El sistema aún puede agotar el tiempo de espera.
- Se conservan la fuente firmada del fork, las preferencias de actualización, los gestos de color y los lectores OCR persistentes.
