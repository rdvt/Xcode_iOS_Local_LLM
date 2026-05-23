# LocalLLM (iOS 26) — Cliente local/cloud de LLM + Stable Diffusion (Core ML)

Este proyecto es una app iOS nativa en SwiftUI pensada como guía práctica para aprender a construir un **cliente de LLM** que soporte:

- Chat con historial (SwiftData)
- Inferencia **local** (GGUF/llama.cpp) y **cloud** (OpenAI-compatible)
- Servidor local **OpenAI-compatible** (para que otras apps en tu red le hablen)
- Catálogo y descarga de modelos desde **Hugging Face** (con token opcional)
- Generación de imagen con **Stable Diffusion vía Core ML** (paquetes “compiled”)
- Importación/gestión de archivos por Finder (File Sharing), logs, tareas y ajustes

## Requisitos

- macOS + Xcode (iOS SDK 26.x)
- iPhone/iPad con iOS 26.x (recomendado para pruebas reales)
- Para LLM local: un modelo **.gguf**
- Para imagen local: un paquete de Stable Diffusion **Core ML “compiled”** (normalmente viene como `.zip`)

## Ejecutar

1) Abre `LocalLLM.xcodeproj` en Xcode  
2) Selecciona un dispositivo (ideal: iPhone real)  
3) Build & Run

## Funcionalidades (vista de usuario)

- **Inicio**: lista de chats recientes y botón para crear chat.
- **Chat**: conversaciones, envío de mensajes, adjuntar imagen desde Fotos.
- **Modelos**:
  - Importar `.gguf`
  - Descargar por URL directa (https)
  - Listado de Hugging Face (búsqueda, filtros, presets)
  - Seleccionar modelo activo y borrar modelos
- **Imagen**:
  - Instalar paquetes `.zip` de Stable Diffusion (Core ML) y generar imágenes
  - Guardar en Fotos o compartir la imagen generada
- **Servidor**: iniciar/detener un servidor local con rutas OpenAI-like.
- **Tareas**: ejemplo simple de CRUD con SwiftData.
- **Ajustes**: tema, modo de inferencia (local/cloud), endpoint cloud, keys, HF token, etc.
- **Logs**: registro de eventos y errores (con opción para copiar).

## Arquitectura (guía de aprendizaje)

La app sigue un patrón simple: **servicios/stores observables** inyectados por `environment(...)` y un contenedor SwiftData.

### Punto de entrada

- `LocalLLM/LocalLLM/LocalLLMApp.swift`
  - Crea e inyecta:
    - `AppSettings` (preferencias + Keychain)
    - `AppLogStore` (logs)
    - `LocalModelStore` (modelos GGUF)
    - `StableDiffusionStore` (paquetes SD)
    - `LocalOpenAIServer` (servidor)
    - `InferenceService` (motor principal de generación)
  - Configura SwiftData con `ChatSession`, `ChatMessage`, `AppTask`.

### UI principal

- `LocalLLM/LocalLLM/ContentView.swift`
  - `TabView` con pantallas: Inicio / Chat / Modelos / Imagen / Servidor / Tareas / Ajustes / Logs

- `LocalLLM/LocalLLM/Views.swift`
  - Implementa la mayoría de las pantallas.

### Persistencia (SwiftData)

- `LocalLLM/LocalLLM/Item.swift`
  - `ChatSession` ↔ `ChatMessage` (relación con delete cascade)
  - `AppTask`

### Ajustes y secretos (UserDefaults + Keychain)

- `LocalLLM/LocalLLM/AppSettings.swift`
  - Preferencias: tema, modo de inferencia, endpoint cloud, modelo cloud, temperatura, max tokens, etc.
  - Tokens sensibles (API keys) se guardan en Keychain.
  - Incluye token de Hugging Face (si tienes acceso a repos privados o quieres menos rate-limit).

### Logs internos

- `LocalLLM/LocalLLM/AppLogStore.swift`
  - Mantiene una lista acotada (por ejemplo 200 entradas).
  - Imprime también a consola para depurar.

### Modelos GGUF (archivos)

- `LocalLLM/LocalLLM/LocalModelStore.swift`
  - Directorio: `Documents/Models`
  - Importación desde `fileImporter`
  - Descarga por URL con progreso
  - Flujo Finder: si Finder no deja escribir dentro de subcarpetas, puedes copiar `.gguf` al raíz de `Documents` y la app los detecta y ofrece moverlos a `Models`.

### Inferencia (núcleo)

- `LocalLLM/LocalLLM/InferenceService.swift`
  - `generate(...)` decide modo local/cloud según ajustes.
  - Cloud: POST a `{baseURL}/v1/chat/completions` (OpenAI-compatible) usando `URLSession`.
  - Local: llama a `LocalLlamaEngine` (llama.cpp) con un prompt renderizado a texto.

### Servidor local OpenAI-compatible

- `LocalLLM/LocalLLM/LocalOpenAIServer.swift`
  - HTTP mínimo sobre `Network` (`NWListener`).
  - Endpoints:
    - `GET /health`
    - `GET /v1/models`
    - `POST /v1/chat/completions`
    - `POST /v1/completions`
  - Auth opcional con `Authorization: Bearer ...` si se configuró API key del servidor.

### Stable Diffusion (Core ML)

- `LocalLLM/LocalLLM/StableDiffusionStore.swift`
  - Directorio: `Documents/StableDiffusion`
  - Soporta instalación desde `.zip`:
    - descomprime
    - normaliza nombres y ubicación de recursos típicos (tokenizer y modelos `.mlmodelc`)
    - elimina el `.zip` al finalizar
  - Genera imágenes con `StableDiffusionPipeline` (paquete `apple/ml-stable-diffusion`).

## Modelos: qué usar y cómo elegir

### Chat local (GGUF)

- Recomendado en móvil: **3B–7B** con quant **Q4/Q5**.
- Buen balance: `Q4_K_M` (o `Q5_K_M` si priorizas calidad y tienes RAM).
- Si la app se cierra al cargar: el modelo es demasiado grande para la RAM disponible o el contexto/tokens es alto.

### Chat cloud (OpenAI-compatible)

- Útil si quieres máxima calidad o respuestas largas sin cargar el dispositivo.
- Configura en Ajustes:
  - Base URL (tu proveedor OpenAI-compatible)
  - Modelo
  - API key

### Imagen local (Stable Diffusion Core ML)

- Necesitas un paquete **Core ML compilado** (normalmente “compiled”).
- Probado: https://huggingface.co/apple/coreml-stable-diffusion-1-4-palettized (usando el `.zip` de los archivos “compiled”).
- Variantes recomendadas en iPhone:
  - “palettized” (menos memoria)
  - “split_einsum/_v2” si usarás CPU+NE (Neural Engine)
- Si falla al generar por falta de archivos, el zip probablemente no era un paquete “compiled” completo.

## Hugging Face (catálogo)

En **Modelos → Hugging Face** tienes:

- Búsqueda por texto
- Filtros por tipo (pipeline_tag)
- “Solo GGUF” (para chat local)
- Orden (descargas/actualizado/upvotes/tendencia)
- Presets: LLM recomendados, Top 7B, Modelos para iPhone, Stable Diffusion, LoRA

Token:
- Ajustes → Hugging Face → guarda tu token `hf_...` (Keychain).

## Finder (cable) — mover archivos desde macOS

La app habilita **File Sharing** para que aparezca en Finder:

- Finder → iPhone → Archivos → LocalLLM
- Puedes copiar `.gguf` o `.zip` ahí.

Notas:
- Si Finder no deja crear/usar subcarpetas, copia archivos al raíz.
- La app detecta `.gguf` en `Documents` y te ofrece moverlos a `Documents/Models`.
- La pestaña Imagen detecta `.zip` en `Documents` o `StableDiffusion/Downloads`.

## Permisos (privacidad)

Para evitar crashes por privacidad, el `Info.plist` incluye:

- `NSPhotoLibraryUsageDescription` (adjuntar imágenes en chat)
- `NSPhotoLibraryAddUsageDescription` (guardar imágenes generadas en Fotos)

## Seguridad

- No se imprimen tokens en logs (se sanitizan).
- Servidor local: usa API key si lo expones en red.
- La app corre en sandbox iOS: no tiene permisos para “dañar” el sistema, pero puede usar CPU/RAM intensivamente si cargas modelos grandes.

## Extensiones recomendadas (para desarrollo)

- Streaming real para cloud (SSE / `chat.completions` streaming)
- Paginación en catálogo Hugging Face (“Cargar más”)
- Validación del paquete de Stable Diffusion (mostrar checklist de archivos encontrados)
- Métricas: tokens/s, tiempo total, RAM estimada por modelo

## Estructura de archivos (resumen)

- `LocalLLM/LocalLLMApp.swift` — composición e inyección de servicios
- `LocalLLM/ContentView.swift` — tabs principales
- `LocalLLM/Views.swift` — pantallas (chat/modelos/imagen/servidor/ajustes/logs)
- `LocalLLM/Item.swift` — SwiftData models
- `LocalLLM/InferenceService.swift` — inferencia local/cloud
- `LocalLLM/LocalOpenAIServer.swift` — servidor local OpenAI-like
- `LocalLLM/LocalModelStore.swift` — gestión de `.gguf`
- `LocalLLM/StableDiffusionStore.swift` — gestión de SD Core ML
- `Info.plist` — file sharing + permisos

By Demian
