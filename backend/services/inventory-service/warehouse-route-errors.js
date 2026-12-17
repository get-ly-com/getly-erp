// Shared error reply for the warehouse plan routes.
// The pure calc modules and the route body checks throw TypeError for bad input: that is the caller's
// mistake (400) and the message is safe to show. Anything else goes through the service's own sendError.
const sendPlanError = (res, sendError, error) => {
  if (error instanceof TypeError) return res.status(400).json({ error: error.message });
  return sendError(res, error);
};

module.exports = { sendPlanError };
