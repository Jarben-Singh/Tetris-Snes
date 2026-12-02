; ============================================================
; audio.asm - Musica con el driver de SNES GSS
; ------------------------------------------------------------
; La SNES no toca sonido desde el 65816: el chip de audio es
; otro procesador (SPC700) con su propia RAM de 64 KB. El 65816
; solo habla con el a traves de 4 puertos de 8 bits:
;
;   $2140-$2143  escribir = mandar al SPC700
;                leer     = lo que el SPC700 contesta
;
; Al encender, el SPC700 corre un cargador en ROM (IPL) que
; recibe bytes por esos puertos y los copia a su RAM. Asi se
; sube el driver de SNES GSS (audio/spc700.bin) y despues la
; cancion (audio/music_1.bin). Ambos .bin los exporto la
; herramienta SNES GSS y empiezan con 2 bytes de tamano.
;
; Comandos del driver (el codigo va en el puerto 0, el
; parametro en los puertos 2-3): el driver toma el comando,
; incrementa el puerto 3 como acuse y deja el puerto 0 en 0
; cuando esta listo para el siguiente.
;
; La cancion ya trae su punto de bucle (cada canal termina con
; un salto a su inicio), asi que el driver la repite sola.
;
; Uso:
;   AudioInit  al arrancar, con el NMI apagado
;   MusicPlay  al empezar la partida: la vuelve a subir y la
;              toca desde el principio
;   MusicStop  al regresar a la pantalla de inicio
; ============================================================

.DEFINE APUIO0  $2140
.DEFINE APUIO1  $2141
.DEFINE APUIO2  $2142
.DEFINE APUIO3  $2143

; Comandos del driver de SNES GSS (snes/sneslib.h)
.DEFINE SCMD_INITIALIZE     $01   ; inicializar el DSP
.DEFINE SCMD_LOAD           $02   ; regresar al IPL para subir datos
.DEFINE SCMD_MUSIC_PLAY     $06   ; tocar la cancion cargada
.DEFINE SCMD_MUSIC_STOP     $07   ; detener la cancion

; El driver se sube a $0200 de la RAM del SPC700. En su
; cabecera, en el offset 14 del .bin (12 del codigo, contando
; los 2 bytes de tamano), guarda donde espera la cancion.
.DEFINE SPC_DRIVER_ADDR     $0200
.DEFINE SPC_MUSIC_ADDR_OFS  14


; ============================================================
; AudioInit
;
; Sube el driver al SPC700 e inicializa el DSP. Llamar una vez
; al arrancar, con el NMI apagado. Preserva P, X e Y.
; ============================================================

AudioInit:
    PHP
    AI16
    PHX
    PHY

    LDA #(Spc700Driver + 2)
    STA AUDIO_PTR
    A8
    LDA #:Spc700Driver
    STA AUDIO_PTR + 2
    A16
    LDA.l Spc700Driver          ; tamano del codigo
    TAX
    LDA #SPC_DRIVER_ADDR
    JSR AudioUpload

    A8
    LDA #SCMD_INITIALIZE
    JSR AudioCommand

    AI16
    PLY
    PLX
    PLP
    RTS


; ============================================================
; MusicPlay
;
; Toca la cancion de fondo desde el principio, en bucle.
; Siempre la vuelve a subir: SCMD_LOAD deja el driver en el
; IPL y, al terminar la carga, el driver arranca de nuevo con
; la cancion en su primer compas. La carga tarda unos frames.
; Preserva P, X e Y.
; ============================================================

MusicPlay:
    PHP
    AI16
    PHX
    PHY

    A8
    LDA #SCMD_MUSIC_STOP
    JSR AudioCommand
    LDA #SCMD_LOAD
    JSR AudioCommand

    A16
    LDA #(Music1Data + 2)
    STA AUDIO_PTR
    A8
    LDA #:Music1Data
    STA AUDIO_PTR + 2
    A16
    LDA.l Music1Data            ; tamano de la cancion
    TAX
    LDA.l Spc700Driver + SPC_MUSIC_ADDR_OFS
    JSR AudioUpload

    A8
    LDA #SCMD_MUSIC_PLAY
    JSR AudioCommand

    AI16
    PLY
    PLX
    PLP
    RTS


; ============================================================
; MusicStop
;
; Detiene la cancion (key off en todos sus canales).
; Preserva P, X e Y.
; ============================================================

MusicStop:
    PHP
    A8
    LDA #SCMD_MUSIC_STOP
    JSR AudioCommand
    PLP
    RTS


; ============================================================
; AudioCommand
;
; Manda un comando al driver, con parametro 0.
; Entrada: A (8 bits) = comando SCMD_*.
; Espera el acuse, salvo para SCMD_LOAD: ahi el driver salta
; al IPL y el acuse es el $AA que espera AudioUpload.
; Preserva P, X e Y.
; ============================================================

AudioCommand:
    PHP
    A8
    XBA                         ; el comando queda en B

AudioCommand_WaitReady:
    LDA APUIO0                  ; 0 = driver libre
    BNE AudioCommand_WaitReady

    LDA APUIO3                  ; contador de comandos del driver:
    PHA                         ; si cambia, el comando se tomo (1,S)

    STZ APUIO1
    STZ APUIO2                  ; parametro = 0
    STZ APUIO3
    XBA                         ; A = comando
    STA APUIO0

    CMP #SCMD_LOAD
    BEQ AudioCommand_Done

    ; Acuse: el driver devuelve el codigo en el puerto 0, pero
    ; lo vuelve a poner en 0 al terminar y un NMI aqui podria
    ; perderlo; el puerto 3 se queda cambiado, asi que tambien
    ; cuenta.
AudioCommand_WaitAck:
    LDA APUIO0
    BNE AudioCommand_Done
    LDA APUIO3
    CMP 1,S
    BEQ AudioCommand_WaitAck

AudioCommand_Done:
    PLA
    PLP
    RTS


; ============================================================
; AudioUpload
;
; Sube un bloque a la RAM del SPC700 con el protocolo del IPL y
; despues arranca el driver en $0200. El SPC700 debe estar en
; el IPL (al encender, o tras SCMD_LOAD).
; Entrada (A, X, Y en 16 bits):
;   AUDIO_PTR (3 bytes) = origen en ROM (sin los 2 de tamano)
;   X = tamano en bytes (mayor que 0)
;   A = direccion destino en la RAM del SPC700
; Preserva P. No preserva X ni Y.
;
; Protocolo del IPL: cada byte va en el puerto 1 y un contador
; (0, 1, 2...) en el puerto 0; el SPC700 devuelve el contador
; en el puerto 0 cuando ya lo copio. El byte se escribe antes
; que el contador para que el SPC700 nunca lea uno viejo.
; ============================================================

AudioUpload:
    PHP
    SEI
    AI16
    PHA                         ; destino

    A8
    LDA #$AA                    ; el IPL anuncia $AA/$BB cuando esta listo
AudioUpload_WaitIpl:
    CMP APUIO0
    BNE AudioUpload_WaitIpl

    A16
    PLA
    STA APUIO2                  ; puertos 2-3 = destino
    A8
    LDA #$01
    STA APUIO1                  ; distinto de 0 = viene un bloque
    LDA #$CC                    ; $CC = empezar
    STA APUIO0
AudioUpload_WaitStart:
    CMP APUIO0
    BNE AudioUpload_WaitStart

    LDY #$0000
AudioUpload_Byte:
    LDA [AUDIO_PTR],Y
    STA APUIO1                  ; dato
    TYA                         ; byte bajo de Y = contador
    STA APUIO0
AudioUpload_WaitByte:
    CMP APUIO0
    BNE AudioUpload_WaitByte
    INY
    DEX
    BNE AudioUpload_Byte

    ; Fin: contador + 2 con el puerto 1 en 0 = saltar a la
    ; direccion de los puertos 2-3. A tiene el ultimo contador.
    PHA
    A16
    LDA #SPC_DRIVER_ADDR
    STA APUIO2
    A8
    STZ APUIO1
    PLA
    CLC
    ADC #$02
    STA APUIO0
AudioUpload_WaitJump:
    CMP APUIO0
    BNE AudioUpload_WaitJump

    ; El driver arranco cuando deja los cuatro puertos en 0.
    A16
AudioUpload_WaitDriver:
    LDA APUIO0
    ORA APUIO2
    BNE AudioUpload_WaitDriver

    PLP
    RTS

; El modulo que sigue en main.asm se ensamblaba con A en 8 bits
; e indices en 16 (como deja sram.asm): dejar al ensamblador asi.
.ACCU 8
.INDEX 16
