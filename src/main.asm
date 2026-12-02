; ============================================================
; ProyectoTetris - main.asm
; Prueba de compilación base con WLA-DX para SNES (65816)
; Objetivo: verificar que el toolchain compila y arma un ROM
;           válido. Solo pone un color de fondo en pantalla.
; ============================================================

.INCLUDE "header.asm"

; --- Infraestructura (Manuel) -------------------------------
.INCLUDE "../include/hardware.inc"
.INCLUDE "../include/ram_map.inc"
.INCLUDE "../include/vram_map.inc"
.INCLUDE "../include/macros.inc"

.BANK 0 SLOT 0
.ORG 0
.SECTION "MainCode"

; ------------------------------------------------------------
; Handlers vacíos (por ahora no usamos COP/BRK/ABORT/IRQ)
; ------------------------------------------------------------
EmptyHandler:
    RTI

; ------------------------------------------------------------
; Rutina de VBlank (NMI) - por ahora vacía, solo confirma
; que la interrupción no rompe nada
; ------------------------------------------------------------
VBlank:
    JMP VBlankHandler

; ------------------------------------------------------------
; Punto de entrada
; ------------------------------------------------------------
Start:
    SEI                 ; deshabilitar interrupciones IRQ
    CLC
    XCE                 ; entrar en modo nativo 65816

    REP #$18            ; A y X/Y a 16 bits, modo decimal off
    .ACCU 16
    .INDEX 16

    LDX #$1FFF
    TXS                 ; inicializar stack pointer

    ; --------------------------------------------------------
    ; La WRAM arranca con basura: si no se limpia, variables
    ; como OAM_DIRTY tienen valores aleatorios y el NMI manda
    ; un buffer de OAM lleno de basura a la pantalla.
    ; --------------------------------------------------------
    JSR ClearWRAM

    ; Record guardado en la SRAM con bateria (engine/sram.asm).
    ; Despues de ClearWRAM, que deja TOP_SCORE en 0.
    JSR SramLoadTopScore

    ; --------------------------------------------------------
    ; Apagar la pantalla mientras inicializamos
    ; --------------------------------------------------------
    SEP #$20
    .ACCU 8
    LDA #$8F            ; forced blank, brillo 0
    STA $2100           ; INIDISP

    LDA #$00
    STA $4200           ; NMITIMEN - deshabilitar NMI por ahora

    ; Subir el driver de sonido al SPC700 (engine/audio.asm).
    ; La musica empieza con la partida (StartGame).
    JSR AudioInit
    SEP #$20
    .ACCU 8

    ; --------------------------------------------------------
    ; Pantallas de arranque, cada una con fundido a negro,
    ; antes de la pantalla de inicio: creditos y luego el
    ; agradecimiento a Alekséi Pázhitnov. Pisan VRAM y CGRAM,
    ; por eso van ANTES de limpiarlas (game/splash.asm).
    ; Salen en forced blank.
    ; --------------------------------------------------------
    JSR ShowCreditsScreen
    JSR ShowThanksScreen
    SEP #$20
    .ACCU 8

    ; --------------------------------------------------------
    ; Limpiar VRAM completa (evita basura al encender)
    ; VRAM son 64KB = 0x8000 words; cada STZ de 16 bits a
    ; $2118 escribe un word completo (low->$2118, high->$2119)
    ; y el puerto autoincrementa la dirección.
    ; --------------------------------------------------------
    SEP #$20
    .ACCU 8
    LDA #$80
    STA $2115           ; VMAIN: incrementar tras escribir high byte ($2119)
    REP #$20
    .ACCU 16
    LDA #$0000
    STA $2116           ; VMADD = 0 (16 bits, cubre $2116/$2117)

    LDX #$8000          ; 0x8000 words = 64KB
ClearVRAMLoop:
    STZ $2118
    DEX
    BNE ClearVRAMLoop

    ; --------------------------------------------------------
    ; Limpiar CGRAM (paletas) a 0
    ; OJO: a diferencia de VRAM ($2118/$2119, que SÍ son dos
    ; registros distintos y consecutivos), CGDATA ($2122) es
    ; UN SOLO registro que se escribe dos veces seguidas (low,
    ; luego high) para completar un color. Una escritura de 16
    ; bits aquí escribiría por error en $2123 (otro registro,
    ; W12SEL), así que esto debe hacerse en modo de 8 bits.
    ; 256 colores x 2 bytes = 512 escrituras de 1 byte.
    ; --------------------------------------------------------
    SEP #$20
    .ACCU 8
    LDA #$00
    STA $2121           ; CGADD = 0
    LDX #$0200          ; 512 bytes (256 colores x 2 bytes)
ClearCGRAMLoop:
    STZ $2122
    DEX
    BNE ClearCGRAMLoop

    ; --------------------------------------------------------
    ; Poner un color de fondo (backdrop) visible como prueba
    ; Color índice 0 de CGRAM = color de fondo cuando no hay
    ; capas encima. Lo ponemos en azul para confirmar que
    ; la PPU está viva.
    ; --------------------------------------------------------
    SEP #$20
    .ACCU 8
    LDA #$00
    STA $2121           ; CGADD = 0 (color de backdrop)
    ; Formato BGR555: bits 0-4=rojo, 5-9=verde, 10-14=azul
    ; Azul puro (31) => valor = 0x7C00
    LDA #$00            ; low byte
    STA $2122
    LDA #$7C            ; high byte
    STA $2122

    ; --------------------------------------------------------
    ; DMA: transferir los tiles de las piezas a VRAM
    ; Los ponemos en la dirección word $0000, que coincide con
    ; "name base" = 0 que configuraremos en OBSEL más abajo.
    ; Canal DMA 0, modo 1 (2 registros, 1 escritura c/u,
    ; alternando) hacia VMDATAL/VMDATAH ($2118/$2119).
    ; --------------------------------------------------------
    LDA #$00
    STA $2116           ; VMADDL = 0
    STA $2117           ; VMADDH = 0
    LDA #$80
    STA $2115           ; VMAIN: incrementar tras escribir high byte

    LDA #$01
    STA $4300           ; DMAP0: modo 1
    LDA #$18
    STA $4301           ; BBAD0: destino = $2118 (VMDATAL)

    REP #$20
    .ACCU 16
    LDA #TetrisPieces_til
    STA $4302           ; A1T0L/H: dirección origen (16 bits)
    SEP #$20
    .ACCU 8
    LDA #:TetrisPieces_til
    STA $4304           ; A1B0: banco de origen

    REP #$20
    .ACCU 16
    LDA #(TetrisPieces_tilend-TetrisPieces_til)
    STA $4305           ; DAS0L/H: tamaño de la transferencia

    SEP #$20
    .ACCU 8
    LDA #$01
    STA $420B           ; MDMAEN: disparar canal 0

    ; --------------------------------------------------------
    ; DMA: transferir la paleta a CGRAM
    ; Las paletas de sprites ocupan las entradas 128-255 de
    ; CGRAM. La primera paleta de sprite (paleta 0 de OBJ)
    ; empieza en la entrada 128 ($80).
    ; Modo 0 (1 registro, 1 escritura) hacia CGDATA ($2122).
    ; --------------------------------------------------------
    LDA #$80
    STA $2121           ; CGADD = 128 (primera paleta de sprite)

    LDA #$00
    STA $4300           ; DMAP0: modo 0
    LDA #$22
    STA $4301           ; BBAD0: destino = $2122 (CGDATA)

    REP #$20
    .ACCU 16
    LDA #TetrisPieces_pal
    STA $4302
    SEP #$20
    .ACCU 8
    LDA #:TetrisPieces_pal
    STA $4304

    REP #$20
    .ACCU 16
    LDA #(TetrisPieces_palend-TetrisPieces_pal)
    STA $4305

    SEP #$20
    .ACCU 8
    LDA #$01
    STA $420B           ; disparar canal 0 otra vez

    ; --------------------------------------------------------
    ; Fondo del tablero en BG1 (tiles, tilemap, paleta y
    ; registros de la capa). Ver engine/ppu.asm.
    ; --------------------------------------------------------
    JSR LoadBackgroundTetris1

    ; --------------------------------------------------------
    ; Bloques fijos del tablero en BG2 (tiles de las piezas,
    ; paleta 1 de BG y registros de la capa). Ver engine/ppu.asm.
    ; --------------------------------------------------------
    JSR LoadBoardLayer

    ; Digitos 0-9 del HUD (tiles de sprite). Despues del DMA de
    ; TetrisPieces, que llena todos los tiles de OBJ.
    JSR LoadHudDigits

    ; Pantalla de inicio (tiles, tilemap y paleta propios). El
    ; juego arranca mostrandola; START pasa al fondo del juego
    ; (game/states.asm).
    JSR LoadTitleScreen

    ; --------------------------------------------------------
    ; OBSEL: tamaño de sprite = 8x8 (chico) / 16x16 (grande).
    ; Como ahora TODOS nuestros diseños son de 8x8, vamos a usar
    ; siempre el tamaño "chico" (size bit = 0 en OAM), así que
    ; esta selección 0..7 no importa demasiado, pero la dejamos
    ; en 0 (8x8/16x16) por si luego necesitas piezas grandes.
    ; name select = 0, name base = 0 (coincide con el DMA de
    ; arriba, que puso los tiles en word $0000 de VRAM)
    ; --------------------------------------------------------
    LDA #$00
    STA $2101

    ; --------------------------------------------------------
    ; Esconder los 128 sprites en el buffer espejo de OAM.
    ; Todo el dibujo de sprites pasa por OAM_BUFFER (con
    ; OamSetSprite) y el NMI lo manda a la OAM real.
    ; --------------------------------------------------------
    JSR OamBufferInit

    ; --------------------------------------------------------
    ; Mandar el buffer a la OAM ya, mientras la pantalla sigue
    ; apagada (forced blank), para que el primer frame no
    ; muestre lo que haya quedado en la OAM real.
    ; --------------------------------------------------------
    JSR OamFlush
    STZ OAM_DIRTY

    ; --------------------------------------------------------
    ; Configurar modo de fondo simple (modo 1) y activar
    ; la capa de sprites (OBJ) además del backdrop
    ; --------------------------------------------------------
    LDA #$01
    STA $2105           ; BGMODE = modo 1

    ; BG1SC, BG12NBA y TM (capas visibles) los pone
    ; ShowTitleScreen: se empieza en la pantalla de inicio.
    JSR ShowTitleScreen

    ; --------------------------------------------------------
    ; Encender pantalla con brillo máximo
    ; --------------------------------------------------------
    LDA #$0F            ; brillo completo, sin forced blank
    STA $2100

    ; --------------------------------------------------------
    ; Infraestructura: input + temporizacion  (Manuel)
    ; --------------------------------------------------------
    JSR InputInit
    JSR TimingInit

    ; La semilla del generador y la primera pieza ya no van
    ; aqui: las arranca StartGame (game/states.asm) al presionar
    ; START en la pantalla de inicio.
    LDA #STATE_TITLE
    STA GAME_STATE

    ; Habilitar NMI (bit7) + lectura automatica del control (bit0)
    LDA #$81
    STA NMITIMEN

    CLI                 ; habilitar interrupciones

    ; --------------------------------------------------------
    ; Bucle principal: una vuelta por frame.
    ; El NMI ya leyó el control; aquí se actualiza la pieza
    ; y se dibuja en el buffer de OAM (el siguiente NMI lo
    ; manda a la pantalla).
    ; --------------------------------------------------------
MainLoop:
    JSR WaitFrame             ; esperar al siguiente frame
    JSR RandomAdvance         ; mantener el generador revolviendose

    LDA GAME_STATE
    CMP #STATE_PLAYING
    BEQ MainLoop_Playing
    JSR TitleUpdate           ; pantalla de inicio: esperar START
    JMP MainLoop

MainLoop_Playing:
    JSR GravityShouldFall     ; A (8 bits) = 1 si toca bajar este frame
    CMP #$00                  ; el PLP de la funcion no deja la bandera
    BEQ MainLoop_NoFall        ; Z lista: hay que releerla aqui
    JSR ActivePieceApplyGravity
    ; Si hubo game over, GameOver ya paso al titulo y escondio
    ; los sprites: no volver a dibujar la pieza ni el HUD.
    LDA GAME_STATE
    CMP #STATE_PLAYING
    BEQ MainLoop_NoFall
    JMP MainLoop
MainLoop_NoFall:
    JSR ActivePieceUpdate
    JSR DrawActivePiece
    JSR DrawNextPiece         ; cuadro NEXT del HUD (preserva P)
    JSR DrawLinesCounter      ; cuadro LINES del HUD (preserva P)
    JSR DrawLevelCounter      ; cuadro LEVEL del HUD (preserva P)
    JSR DrawScoreCounter      ; cuadro SCORE del HUD (preserva P)
    JSR DrawTopScoreCounter   ; cuadro TOP del HUD (preserva P)
    SEP #$20            ; DrawActivePiece no restaura P:
    .ACCU 8             ; deja A en 8 bits y X/Y en 16
    REP #$10
    .INDEX 16
    JMP MainLoop

; ------------------------------------------------------------
; Tabla de las piezas. Orden: I, O, T, S, Z, J, L
; PieceTileTable: tile del bloque de cada pieza (la usa
; DrawActivePiece en game/piece.asm). Ajústala si el
; color no coincide con la pieza esperada.
; ------------------------------------------------------------
PieceTileTable:
.db 0, 1, 2, 3, 4, 5, 6


; ------------------------------------------------------------
; Modulos de infraestructura (Manuel)
; ------------------------------------------------------------

.INCLUDE "core/init.asm"
.INCLUDE "core/nmi.asm"
.INCLUDE "core/irq.asm"
.INCLUDE "engine/timing.asm"
.INCLUDE "engine/random.asm"
.INCLUDE "game/input.asm"

; ------------------------------------------------------------
; Carga de graficos (DMA a VRAM/CGRAM y fondos)
; ------------------------------------------------------------

.INCLUDE "engine/dma.asm"
.INCLUDE "engine/ppu.asm"
.INCLUDE "engine/sram.asm"
.INCLUDE "engine/audio.asm"


; ------------------------------------------------------------
; Datos y logica de piezas
; ------------------------------------------------------------

.INCLUDE "data/tables.asm"
.INCLUDE "game/piece.asm"
.INCLUDE "game/board.asm"
.INCLUDE "game/score.asm"
.INCLUDE "game/states.asm"
.INCLUDE "game/splash.asm"
.INCLUDE "data/digits.asm"


.ENDS


; ------------------------------------------------------------
; Datos graficos (generados por gfx4snes)
; ------------------------------------------------------------

.BANK 1 SLOT 0
.ORG 0
.SECTION "GraphicsData"

.INCLUDE "data/TetrisPieces_data.as"
.INCLUDE "data/BackgroundTetris1_data.as"
.INCLUDE "data/TitleStart_data.as"

.ENDS

; Pantallas de arranque (~21 KB): en su propio banco para
; no llenar el banco 1.
.BANK 2 SLOT 0
.ORG 0
.SECTION "SplashData"

.INCLUDE "data/Splash_data.as"

.ENDS

; ------------------------------------------------------------
; Audio (exportado con SNES GSS, ver engine/audio.asm). Cada
; .bin empieza con 2 bytes de tamano.
; ------------------------------------------------------------
.BANK 3 SLOT 0
.ORG 0
.SECTION "AudioData"

Spc700Driver:               ; driver del SPC700 (~16 KB)
.INCBIN "../audio/spc700.bin"
Music1Data:                 ; cancion de fondo de la partida
.INCBIN "../audio/music_1.bin"

.ENDS