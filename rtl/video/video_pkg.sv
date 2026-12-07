// Types and functions shared by the CGA and the video output.
package video_pkg;

    // RGBI color index to 24-bit RGB {R, G, B}: each component is AAh for its color bit
    // plus 55h for intensity, except color 6, which is brown (green 55h) as on the IBM 5153
    function automatic logic [23:0] rgbi_to_rgb(logic [3:0] c);
        logic [7:0] r, g, b, i;
        i = c[3] ? 8'h55 : 8'h00;
        r = (c[2] ? 8'hAA : 8'h00) + i;
        g = (c[1] ? 8'hAA : 8'h00) + i;
        b = (c[0] ? 8'hAA : 8'h00) + i;
        if (c == 4'd6) begin
            g = 8'h55;
        end
        return {r, g, b};
    endfunction

endpackage
