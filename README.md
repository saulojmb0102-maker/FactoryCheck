# FactoryCheck – verificación de señalización y evacuación (iPad Pro M4, LiDAR, sin red)

## Crear el proyecto en Xcode (Mac)
1. Xcode > New Project > iOS > App. Nombre: FactoryCheck. Interface: SwiftUI. Dispositivos: iPad. Deployment: iPadOS 17+.
2. Borra el ContentView.swift por defecto y arrastra todos los .swift de esta carpeta al proyecto.
3. Info (target > Info) añade:
   - `Privacy - Camera Usage Description` = "Necesaria para ubicarte en el plano"
   - (opcional) `Application supports iTunes file sharing` = YES y `Supports opening documents in place` = YES, para sacar fotos/JSON por la app Archivos.
4. Conecta el iPad y ejecuta (ARKit/LiDAR no funcionan en el simulador).

## Preparar el plano (en el PC, antes de ir a la fábrica)
- Convierte DWG a **DXF ASCII** (AutoCAD "Guardar como", BricsCAD o ODA File Converter).
- Soportado: LINE, LWPOLYLINE, CIRCLE, ARC. **Bloques (INSERT) no se expanden**: usa EXPLODE/BURST. Polilíneas antiguas (POLYLINE) conviértelas a LWPOLYLINE.
- Nombra capas con EVAC / SALIDA / RUTA (se dibujan en verde) y EXTINT / PCI (rojo).
- Pasa el DXF al iPad (AirDrop o Archivos) y pulsa "Importar DXF". Queda guardado sin red.

## Marcadores QR
- Contenido de cada QR (texto plano):  `ID|X|Y`  → ejemplo `QR-01|12.50|8.30`
  X e Y son coordenadas del plano DXF (en sus mismas unidades, sean mm o m: la escala se calcula sola).
- Imprímelos en A5/A4, pégalos a ~1.5 m de altura sobre columnas/paredes, uno cada 15–25 m y en cada esquina de recorrido.
- Coloca cada QR exactamente en el punto del plano indicado (mide desde una columna o esquina).

## Uso
1. Escanea 2 QR separados más de 1.5 m: aparece el punto azul con tu dirección en el minimapa.
2. Cada QR adicional corrige la deriva. Toca el minimapa para agrandarlo.
3. Apunta la cruz a una señal/salida/extintor y pulsa Conforme / No conforme / Faltante. Se guarda posición, altura sobre el suelo, foto y nota.
4. Informe PDF → (A3 apaisado) página 1: plano con marcadores numerados por color; siguientes páginas: ficha por hallazgo con foto, nota, coordenadas y mini-plano de localización. Además CSV + DXF con capa OBSERVACIONES (círculos de color con código) para abrir en AutoCAD.

## Ver fotos en la app
Expande el minimapa (icono de flechas) y toca un punto de color: se abre su fotografía y nota.

## Limitaciones conocidas
- Sin compilar ni probar en dispositivo: puede requerir ajustes menores.
- Alcance fiable del LiDAR ≈ 5 m; el QR se ignora si está más lejos.
- Los marcadores 3D de AR solo existen en la sesión actual (los hallazgos sí persisten en findings.json).
- Altura sobre el suelo requiere que ARKit detecte el piso.

## Compilar desde Windows (GitHub Actions + Sideloadly)
1. Crea un repositorio en GitHub y sube el CONTENIDO de esta carpeta a la raíz (project.yml, .github/, los .swift).
2. Pestaña *Actions* > "Build IPA" > *Run workflow* (o se lanza solo al hacer push a main).
3. Si falla, abre el job y copia el error de "Compilar"; corrige el código y vuelve a subir.
4. Al terminar, descarga el artefacto FactoryCheck-ipa (zip con FactoryCheck.ipa).
5. Instala iTunes e iCloud desde apple.com (no Microsoft Store) y Sideloadly. Conecta el iPad, arrastra el .ipa a Sideloadly, pon tu Apple ID y pulsa Start.
6. En el iPad: Ajustes > General > VPN y gestión de dispositivos > Confiar. Activa Modo desarrollador si lo pide.
Con Apple ID gratuito caduca a los 7 días: repite el paso 5 con el mismo .ipa.
