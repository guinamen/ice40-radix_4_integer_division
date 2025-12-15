module radix4_divider #(
    parameter WIDTH = 16
)(
    input  wire clk,
    input  wire rst,
    input  wire start,
    input  wire [WIDTH-1:0] dividend,
    input  wire [WIDTH-1:0] divisor,
    
    output reg  [WIDTH-1:0] quotient,
    output reg  [WIDTH-1:0] remainder,
    output reg  ready,
    output reg  error // Sinaliza divisão por zero
);

    // -- Estados da Máquina de Estados --
    localparam STATE_IDLE  = 2'd0;
    localparam STATE_CALC  = 2'd1;
    localparam STATE_FIX   = 2'd2;
    localparam STATE_DONE  = 2'd3;

    reg [1:0] state;
    
    // Contador de iterações (processa 2 bits por vez)
    // Tamanho suficiente para contar até WIDTH/2
    reg [$clog2(WIDTH):0] count; 

    // Registradores Internos
    // O Resto precisa de bits extras para sinal e overflow durante o cálculo
    // Trabalhamos com aritmética com sinal (signed) internamente
    reg signed [WIDTH+4:0] rem_reg; 
    reg signed [WIDTH+4:0] div_reg; // Divisor estendido
    reg signed [WIDTH-1:0] quo_reg;
    
    // Registrador temporário para o dividendo (para shiftar bits para dentro do resto)
    reg [WIDTH-1:0] div_shift_reg;

    // -- Lógica Combinacional para Seleção do Dígito (q) --
    // O Radix-4 calcula R_next = 4*R_curr - q*D
    // Onde q pertence a {-2, -1, 0, 1, 2}
    
    // 1. Preparar o Resto deslocado (R * 4) + novos 2 bits
    wire signed [WIDTH+4:0] rem_shifted;
    // Pega os 2 bits mais significativos do registrador de deslocamento do dividendo
    wire [1:0] next_bits = div_shift_reg[WIDTH-1:WIDTH-2];
    
    assign rem_shifted = (rem_reg <<< 2) | { {(WIDTH+3){1'b0}}, next_bits };

    // 2. Calcular os 5 candidatos possíveis para o novo resto
    // q = 2  -> R - 2D
    // q = 1  -> R - D
    // q = 0  -> R
    // q = -1 -> R + D
    // q = -2 -> R + 2D
    
    wire signed [WIDTH+4:0] diff_p2 = rem_shifted - (div_reg <<< 1);
    wire signed [WIDTH+4:0] diff_p1 = rem_shifted - div_reg;
    wire signed [WIDTH+4:0] diff_0  = rem_shifted;
    wire signed [WIDTH+4:0] diff_m1 = rem_shifted + div_reg;
    wire signed [WIDTH+4:0] diff_m2 = rem_shifted + (div_reg <<< 1);

    // 3. Calcular magnitudes (valor absoluto) para comparação
    wire [WIDTH+4:0] abs_p2 = (diff_p2 < 0) ? -diff_p2 : diff_p2;
    wire [WIDTH+4:0] abs_p1 = (diff_p1 < 0) ? -diff_p1 : diff_p1;
    wire [WIDTH+4:0] abs_0  = (diff_0  < 0) ? -diff_0  : diff_0;
    wire [WIDTH+4:0] abs_m1 = (diff_m1 < 0) ? -diff_m1 : diff_m1;
    wire [WIDTH+4:0] abs_m2 = (diff_m2 < 0) ? -diff_m2 : diff_m2;

    // 4. Selecionar o 'q' que gera o menor resto absoluto
    // Em hardware real otimizado, isso seria uma Lookup Table (PLA).
    // Aqui usamos comparadores para legibilidade e genericidade.
    reg signed [2:0] selected_q;
    reg signed [WIDTH+4:0] next_rem_val;

    always @(*) begin
        // Lógica de prioridade para encontrar o mínimo
        // Inicializa com q=0
        selected_q = 0;
        next_rem_val = diff_0;
        
        // Comparações sequenciais (sintetiza para árvore de comparadores)
        if (abs_p1 < abs_0) begin
            selected_q = 1;
            next_rem_val = diff_p1;
        end else if (abs_m1 < abs_0) begin
            selected_q = -1;
            next_rem_val = diff_m1;
        end
        
        // Verifica se os +/- 2 são ainda melhores
        // Nota: Comparamos com o "vencedor" anterior (abs da seleção atual)
        if (abs_p2 < ((selected_q == 1) ? abs_p1 : ((selected_q == -1) ? abs_m1 : abs_0))) begin
            selected_q = 2;
            next_rem_val = diff_p2;
        end else if (abs_m2 < ((selected_q == 1) ? abs_p1 : ((selected_q == -1) ? abs_m1 : abs_0))) begin
            selected_q = -2;
            next_rem_val = diff_m2;
        end
    end

    // -- Lógica Sequencial --

    always @(posedge clk or posedge rst) begin
        if (rst) begin
            state <= STATE_IDLE;
            quotient <= 0;
            remainder <= 0;
            ready <= 0;
            error <= 0;
            rem_reg <= 0;
            div_reg <= 0;
            quo_reg <= 0;
            count <= 0;
            div_shift_reg <= 0;
        end else begin
            case (state)
                STATE_IDLE: begin
                    ready <= 0;
                    if (start) begin
                        if (divisor == 0) begin
                            error <= 1;
                            state <= STATE_DONE;
                        end else begin
                            error <= 0;
                            // Inicialização
                            div_shift_reg <= dividend;
                            // Divisor positivo para cálculos internos (extensão de sinal zero)
                            div_reg <= {5'b0, divisor}; 
                            rem_reg <= 0;
                            quo_reg <= 0;
                            // Numero de passos = WIDTH / 2
                            count <= (WIDTH / 2); 
                            state <= STATE_CALC;
                        end
                    end
                end

                STATE_CALC: begin
                    // Atualiza Resto com o valor escolhido pela lógica combinacional
                    rem_reg <= next_rem_val;
                    
                    // Atualiza Quociente: Q_next = 4*Q + q
                    // Como q pode ser negativo, usamos soma algébrica
                    quo_reg <= (quo_reg <<< 2) + selected_q;
                    
                    // Prepara próximo par de bits do dividendo
                    div_shift_reg <= div_shift_reg << 2;
                    
                    count <= count - 1;
                    
                    if (count == 1) begin // Último ciclo
                        state <= STATE_FIX;
                    end
                end

                STATE_FIX: begin
                    // Passo de correção final (Restoring)
                    // Se o resto for negativo, soma o divisor e decrementa o quociente
                    if (rem_reg < 0) begin
                        rem_reg <= rem_reg + div_reg;
                        quo_reg <= quo_reg - 1;
                        // Pode precisar de uma segunda correção em casos raros de borda 
                        // (dependendo da precisão da seleção), mas no SRT padrão 1 passo basta
                        // se o resto ainda for < 0, a lógica aqui precisaria de um 'while' ou outro ciclo.
                        // Para este modelo simples, assumimos convergência.
                    end else if (rem_reg >= div_reg) begin
                        rem_reg <= rem_reg - div_reg;
                        quo_reg <= quo_reg + 1;
                    end else begin
                        state <= STATE_DONE;
                    end
                    
                    // Verificação de segurança para transição de estado imediata
                    if (!(rem_reg < 0) && !(rem_reg >= div_reg))
                         state <= STATE_DONE;
                    else
                         // Fica no estado FIX mais um ciclo se necessário (segurança)
                         state <= STATE_FIX; 
                end

                STATE_DONE: begin
                    quotient <= quo_reg[WIDTH-1:0];
                    remainder <= rem_reg[WIDTH-1:0];
                    ready <= 1;
                    if (!start) begin
                        state <= STATE_IDLE;
                    end
                end
            endcase
        end
    end

endmodule
