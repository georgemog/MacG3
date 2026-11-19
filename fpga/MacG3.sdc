derive_pll_clocks
derive_clock_uncertainty

# core specific constraints
# clk_sys (66.67 MHz, chipset + HPS bridges) and clk_vid (25 MHz, status screen)
# only share two synchronised LED bits.
set_clock_groups -asynchronous \
	-group [get_clocks {emu|pll|pll_inst|altera_pll_i|general[0].gpll~PLL_OUTPUT_COUNTER|divclk}] \
	-group [get_clocks {emu|pll|pll_inst|altera_pll_i|general[1].gpll~PLL_OUTPUT_COUNTER|divclk}]
