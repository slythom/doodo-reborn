// Amis (§2.3) : demande/acceptation, liste avec présence et stats
// compactes, invitation directe en salle. Stockage : internal/store
// (table friends, une ligne par paire non ordonnée).
package hub

import (
	"log/slog"
	"sort"

	"doodo/internal/room"

	"doodo/internal/protocol"
)

// accountOf : id de compte de session, 0 = invité.
func (h *Hub) accountOf(s *session) int64 {
	h.mu.Lock()
	defer h.mu.Unlock()
	return s.accountID
}

// findAccount : session en ligne d'un compte (+ sa conn) — nil, nil si
// hors ligne. Sous h.mu.
func (h *Hub) findAccountLocked(accountID int64) (*conn, *session) {
	for tok, s := range h.sessions {
		if s.accountID == accountID && h.conns[tok] != nil {
			return h.conns[tok], s
		}
	}
	return nil, nil
}

// presenceOf : "online" | "lobby" | "playing" + code de salle.
// Summary() est appelé HORS h.mu — h.emit fait room.mu → h.mu,
// l'inverse ici créerait un cycle de verrouillage.
func (h *Hub) presenceOf(accountID int64) (string, string) {
	h.mu.Lock()
	_, s := h.findAccountLocked(accountID)
	var rm *room.Room
	if s != nil {
		rm = s.room
	}
	h.mu.Unlock()
	if s == nil {
		return "offline", ""
	}
	if rm == nil {
		return "online", ""
	}
	if rm.Summary().State == "playing" {
		return "playing", rm.Code // Code est immuable (set à New)
	}
	return "lobby", rm.Code
}

// pushFriends envoie la liste à jour à un compte précis s'il est en
// ligne (appelé après chaque mutation côté auteur ET côté cible).
func (h *Hub) pushFriends(accountID int64) {
	h.mu.Lock()
	c, s := h.findAccountLocked(accountID)
	h.mu.Unlock()
	if c != nil {
		h.friendList(c, s)
	}
}

// friendList : liste complète — amis acceptés (présence + stats),
// demandes entrantes et sortantes.
func (h *Hub) friendList(c *conn, s *session) {
	if h.store == nil {
		h.sendErr(c, "no_store", "comptes indisponibles sur ce serveur")
		return
	}
	aid := h.accountOf(s)
	if aid == 0 {
		h.sendErr(c, "guest", "amis réservés aux comptes")
		return
	}
	rels, err := h.store.FriendList(aid)
	if err != nil {
		h.sendErr(c, "store_err", "liste d'amis indisponible")
		return
	}
	out := protocol.FriendsList{}
	for _, rel := range rels {
		a, err := h.store.AccountByID(rel.OtherID)
		if err != nil {
			continue // compte supprimé entre-temps
		}
		if rel.Status == "pending" {
			ref := protocol.FriendRef{ID: a.ID, Pseudo: a.Pseudo}
			if rel.Incoming {
				out.RequestsIn = append(out.RequestsIn, ref)
			} else {
				out.RequestsOut = append(out.RequestsOut, ref)
			}
			continue
		}
		fi := protocol.FriendInfo{ID: a.ID, Pseudo: a.Pseudo, Avatar: a.HasAvatar, AvatarKey: a.AvatarKey}
		fi.Presence, fi.Room = h.presenceOf(a.ID)
		if st, err := h.store.Stats(a.ID); err == nil {
			fi.Games, fi.Wins, fi.Elo = st.Games, st.Wins, st.Elo
		}
		out.Friends = append(out.Friends, fi)
	}
	rank := map[string]int{"playing": 0, "lobby": 1, "online": 2, "offline": 3}
	sort.Slice(out.Friends, func(i, j int) bool {
		if rank[out.Friends[i].Presence] != rank[out.Friends[j].Presence] {
			return rank[out.Friends[i].Presence] < rank[out.Friends[j].Presence]
		}
		return out.Friends[i].Pseudo < out.Friends[j].Pseudo
	})
	h.deliver(c, protocol.Envelope{Type: "friends", Data: out})
}

// friendAdd : Target = pseudo du compte visé.
func (h *Hub) friendAdd(c *conn, s *session, m protocol.ClientMsg) {
	if h.store == nil {
		h.sendErr(c, "no_store", "comptes indisponibles sur ce serveur")
		return
	}
	aid := h.accountOf(s)
	if aid == 0 {
		h.sendErr(c, "guest", "amis réservés aux comptes")
		return
	}
	target, err := h.store.AccountByPseudo(m.Target)
	if err != nil {
		h.sendErr(c, "store_err", "recherche impossible")
		return
	}
	if target == nil {
		h.sendErr(c, "unknown_pseudo", "aucun compte sous ce pseudo")
		return
	}
	if target.ID == aid {
		h.sendErr(c, "self", "tu ne peux pas t'ajouter toi-même")
		return
	}
	st, err := h.store.FriendAdd(aid, target.ID)
	if err != nil {
		h.sendErr(c, "store_err", "demande impossible")
		return
	}
	// La cible apprend la demande / l'acceptation si elle est en ligne.
	h.mu.Lock()
	tc, _ := h.findAccountLocked(target.ID)
	h.mu.Unlock()
	if tc != nil {
		kind := "friend_request"
		if st == "accepted" {
			kind = "friend_accepted"
		}
		h.deliver(tc, protocol.Envelope{Type: "notice", Data: protocol.Notice{
			Kind: kind, From: s.name, Friend: aid,
		}})
	}
	h.friendList(c, s)
	h.pushFriends(target.ID)
}

// friendAccept / friendRemove : Friend = id du compte visé.
func (h *Hub) friendAccept(c *conn, s *session, m protocol.ClientMsg) {
	h.friendMutate(c, s, m.Friend, "accept")
}
func (h *Hub) friendRemove(c *conn, s *session, m protocol.ClientMsg) {
	h.friendMutate(c, s, m.Friend, "remove")
}

func (h *Hub) friendMutate(c *conn, s *session, otherID int64, op string) {
	if h.store == nil {
		h.sendErr(c, "no_store", "comptes indisponibles sur ce serveur")
		return
	}
	aid := h.accountOf(s)
	if aid == 0 {
		h.sendErr(c, "guest", "amis réservés aux comptes")
		return
	}
	var ok bool
	var err error
	if op == "accept" {
		ok, err = h.store.FriendAccept(aid, otherID)
	} else {
		ok, err = h.store.FriendRemove(aid, otherID)
	}
	if err != nil {
		h.sendErr(c, "store_err", "opération impossible")
		return
	}
	if !ok {
		h.sendErr(c, "no_relation", "aucune relation à modifier")
		return
	}
	if op == "accept" {
		h.mu.Lock()
		tc, _ := h.findAccountLocked(otherID)
		h.mu.Unlock()
		if tc != nil {
			h.deliver(tc, protocol.Envelope{Type: "notice", Data: protocol.Notice{
				Kind: "friend_accepted", From: s.name, Friend: aid,
			}})
		}
	}
	h.friendList(c, s)
	h.pushFriends(otherID)
}

// friendInvite : Friend = id de l'ami invité dans MA salle. L'invité
// reçoit un notice friend_invite {from, code} — hors ligne = refus.
func (h *Hub) friendInvite(c *conn, s *session, m protocol.ClientMsg) {
	if h.store == nil {
		h.sendErr(c, "no_store", "comptes indisponibles sur ce serveur")
		return
	}
	aid := h.accountOf(s)
	if aid == 0 {
		h.sendErr(c, "guest", "amis réservés aux comptes")
		return
	}
	h.mu.Lock()
	myRoom := s.room
	myName := s.name
	h.mu.Unlock()
	if myRoom == nil {
		h.sendErr(c, "no_room", "rejoins une salle pour inviter")
		return
	}
	// L'invitation exige une amitié acceptée.
	rels, err := h.store.FriendList(aid)
	if err != nil {
		h.sendErr(c, "store_err", "vérification impossible")
		return
	}
	friend := false
	for _, rel := range rels {
		if rel.OtherID == m.Friend && rel.Status == "accepted" {
			friend = true
		}
	}
	if !friend {
		h.sendErr(c, "not_friend", "invitations réservées aux amis")
		return
	}
	h.mu.Lock()
	tc, _ := h.findAccountLocked(m.Friend)
	h.mu.Unlock()
	if tc == nil {
		h.sendErr(c, "offline", "ami hors ligne")
		return
	}
	h.deliver(tc, protocol.Envelope{Type: "notice", Data: protocol.Notice{
		Kind: "friend_invite", From: myName, Code: myRoom.Code,
	}})
	h.deliver(c, protocol.Envelope{Type: "notice", Data: protocol.Notice{
		Kind: "info", Text: "invitation envoyée",
	}})
	slog.Info("friend invite", "from", myName, "room", myRoom.Code)
}
