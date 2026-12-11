package bot

import (
	"math/rand/v2"
	"testing"

	"doodo/internal/game"
)

func newGame(t *testing.T, dice [][]int, cur game.Bid) *game.Game {
	t.Helper()
	ids := make([]string, len(dice))
	for i := range ids {
		ids[i] = string(rune('a' + i))
	}
	g, err := game.New(game.Options{DicePerPlayer: 5, PacoJoker: true,
		CalzaEnabled: true, PalificoEnabled: true},
		ids, rand.New(rand.NewPCG(1, 1+1)))
	if err != nil {
		t.Fatal(err)
	}
	for i, d := range dice {
		g.Players[i].Dice = d
		g.Players[i].DiceCount = len(d)
	}
	g.Current, g.HasBid = cur, true
	return g
}

// #56 : les relances sont naturelles — pacos possibles, faces variées,
// retour de paco pas toujours face 2 — et toujours légales.
func TestRaiseVariety(t *testing.T) {
	b := NewNormal(rand.New(rand.NewPCG(42, 42+1)))

	// Enchère 4×4, le bot détient les 4 — il est sûr de son fait → raise.
	g := newGame(t, [][]int{{4, 4, 4, 4, 1}, {2, 3, 5, 6, 2}, {1, 2, 3, 4, 5}},
		game.Bid{Quantity: 4, Value: 4})
	pacos, faces := 0, map[int]bool{}
	for i := 0; i < 300; i++ {
		a := b.Decide(g, 0)
		if a.Type != game.ActionBid || !g.LegalBid(a.Bid) {
			t.Fatalf("action illégale: %+v", a)
		}
		if a.Bid.Value == game.Paco {
			pacos++
		} else {
			faces[a.Bid.Value] = true
		}
	}
	if pacos == 0 {
		t.Error("jamais d'enchère aux pacos en 300 essais")
	}
	if len(faces) < 3 {
		t.Errorf("faces jamais variées: %v", faces)
	}

	// Enchère courante aux pacos 2×1 : la sortie ne doit pas être
	// toujours face 2.
	g = newGame(t, [][]int{{4, 4, 4, 4, 1}, {2, 3, 5, 6, 2}, {1, 2, 3, 4, 5}},
		game.Bid{Quantity: 2, Value: game.Paco})
	faces = map[int]bool{}
	for i := 0; i < 300; i++ {
		a := b.Decide(g, 0)
		if a.Type != game.ActionBid || !g.LegalBid(a.Bid) {
			t.Fatalf("action illégale: %+v", a)
		}
		faces[a.Bid.Value] = true
	}
	if len(faces) < 3 {
		t.Errorf("retour de paco toujours même face: %v", faces)
	}
}
